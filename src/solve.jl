using JuMP, HiGHS, JSON

function solve_tfe_schedule(input_file::String, output_file::String)
    data = JSON.parsefile(input_file)

    num_days = data["sessionDays"]::Int
    num_rooms = data["sessionRooms"]::Int
    slots_per_day = 4
    num_slots = num_days * slots_per_day  # 12 time slots
    reserve_day = get(data, "reserveDay", 0)::Int

    tfes = data["tfes"]
    num_tfes = length(tfes)
    tfe_codes = [t["code"] for t in tfes]

    # Build jury member set and availability
    # A jury member is identified by email
    jury_emails = String[]
    jury_availability = Dict{String,Vector{Bool}}()
    jury_affiliation = Dict{String,String}()

    # Collect all jury from advisors/readers lists
    for category in ["advisors", "readers"]
        for entry in data[category]
            email = entry["email"]
            if !haskey(jury_availability, email)
                push!(jury_emails, email)
                jury_availability[email] = Bool.(entry["disponibilities"])
            end
            if haskey(entry, "affiliation")
                jury_affiliation[email] = entry["affiliation"]
            end
        end
    end

    # Build TFE -> jury mapping
    tfe_jury = [String[] for _ in 1:num_tfes]
    for (i, t) in enumerate(tfes)
        for a in t["advisors"]
            push!(tfe_jury[i], a["email"])
        end
        for r in t["readers"]
            push!(tfe_jury[i], r["email"])
        end
    end

    # Build TFE -> commission mapping
    tfe_commission = [get(t, "commission", "TBD") for t in tfes]

    # Fixed assignments
    fixed = Dict{String,Int}()
    for f in get(data, "fixed", [])
        fixed[f["code"]] = f["session"]
    end

    # Banned (slot, room) pairs
    banned = Set{Tuple{Int,Int}}()
    for b in get(data, "banned", [])
        push!(banned, (b["slot"], b["room"]))
    end

    # Open slots (default: all open except reserve day)
    open_slots = get(data, "openSlots", nothing)
    if open_slots === nothing
        open_slots = trues(num_slots)
        if reserve_day > 0
            for s in ((reserve_day - 1) * slots_per_day + 1):(reserve_day * slots_per_day)
                if s <= num_slots
                    open_slots[s] = false
                end
            end
        end
    else
        open_slots = Bool.(open_slots)
    end

    # --- Model ---
    model = Model(HiGHS.Optimizer)
    set_silent(model)

    # x[i, s, r] = 1 if TFE i is scheduled in slot s, room r
    @variable(model, x[1:num_tfes, 1:num_slots, 1:num_rooms], Bin)

    # Each TFE is assigned to exactly one (slot, room)
    @constraint(model, assign[i in 1:num_tfes],
        sum(x[i, s, r] for s in 1:num_slots, r in 1:num_rooms) == 1)

    # At most 3 TFEs per (slot, room) — each slot is 2.5h, fits ~3 presentations
    @constraint(model, capacity[s in 1:num_slots, r in 1:num_rooms],
        sum(x[i, s, r] for i in 1:num_tfes) <= 3)

    # Closed slots: no assignments
    for s in 1:num_slots
        if !open_slots[s]
            @constraint(model, [i in 1:num_tfes, r in 1:num_rooms], x[i, s, r] == 0)
        end
    end

    # Banned (slot, room) pairs
    for (s, r) in banned
        @constraint(model, [i in 1:num_tfes], x[i, s, r] == 0)
    end

    # Fixed assignments
    for (code, session) in fixed
        i = findfirst(==(code), tfe_codes)
        if i !== nothing
            # session encoding: slot_index + room_index * 12 (0-based)
            r = div(session, 12) + 1
            s = mod(session, 12) + 1
            @constraint(model, x[i, s, r] == 1)
        end
    end

    # Jury availability: if jury member j is unavailable for slot s,
    # no TFE with j in its jury can be in slot s (any room)
    for (i, jury) in enumerate(tfe_jury)
        for email in jury
            avail = jury_availability[email]
            for s in 1:num_slots
                if !avail[s]
                    @constraint(model, [r in 1:num_rooms], x[i, s, r] == 0)
                end
            end
        end
    end

    # No jury conflicts: a jury member cannot be in two different rooms at the same time slot
    # For each jury member, for each slot, at most one room can have a TFE with that member
    # y[j, s, r] = 1 if jury member j has at least one TFE in (s, r)
    jury_to_tfes = Dict{String,Vector{Int}}()
    for (i, jury) in enumerate(tfe_jury)
        for email in jury
            push!(get!(jury_to_tfes, email, Int[]), i)
        end
    end

    for (email, tfe_indices) in jury_to_tfes
        if length(tfe_indices) > 1
            for s in 1:num_slots
                # At most one room can have TFEs involving this jury member at slot s
                @variable(model, [1:num_rooms], Bin, base_name = "y_$(email)_$(s)")
                y_vars = model[Symbol("y_$(email)_$(s)")]
                @constraint(model, sum(y_vars[r] for r in 1:num_rooms) <= 1)
                for r in 1:num_rooms
                    # If any TFE with this jury member is in (s,r), y must be 1
                    for i in tfe_indices
                        @constraint(model, x[i, s, r] <= y_vars[r])
                    end
                end
            end
        end
    end

    # --- Objective ---
    # Maximize grouping of TFEs with common jury in same (slot, room)
    # and grouping of same commission in same room
    # Penalty for jury members attending many different slots (minimize travel)

    # 1. Reward: TFEs sharing a jury member in the same (slot, room)
    jury_bonus = AffExpr()
    for (email, tfe_indices) in jury_to_tfes
        if length(tfe_indices) > 1
            for s in 1:num_slots, r in 1:num_rooms
                for a in 1:length(tfe_indices)
                    for b in (a+1):length(tfe_indices)
                        i, j = tfe_indices[a], tfe_indices[b]
                        # Linearize: introduce z = x[i,s,r] * x[j,s,r]
                        z = @variable(model, binary = true,
                            base_name = "z_$(email)_$(i)_$(j)_$(s)_$(r)")
                        @constraint(model, z <= x[i, s, r])
                        @constraint(model, z <= x[j, s, r])
                        @constraint(model, z >= x[i, s, r] + x[j, s, r] - 1)
                        add_to_expression!(jury_bonus, 10.0, z)
                    end
                end
            end
        end
    end

    # 2. Reward: TFEs of the same commission in the same room
    commissions = unique(tfe_commission)
    commission_bonus = AffExpr()
    for comm in commissions
        comm_tfes = findall(==(comm), tfe_commission)
        if length(comm_tfes) > 1
            for r in 1:num_rooms
                for a in 1:length(comm_tfes)
                    for b in (a+1):length(comm_tfes)
                        i, j = comm_tfes[a], comm_tfes[b]
                        z = @variable(model, binary = true,
                            base_name = "comm_$(comm)_$(i)_$(j)_$(r)")
                        # z = 1 if both i and j are in room r (any slot)
                        ri = @variable(model, binary = true,
                            base_name = "ri_$(comm)_$(i)_$(r)")
                        rj = @variable(model, binary = true,
                            base_name = "rj_$(comm)_$(j)_$(r)")
                        @constraint(model, ri == sum(x[i, s, r] for s in 1:num_slots))
                        @constraint(model, rj == sum(x[j, s, r] for s in 1:num_slots))
                        @constraint(model, z <= ri)
                        @constraint(model, z <= rj)
                        @constraint(model, z >= ri + rj - 1)
                        add_to_expression!(commission_bonus, 1.0, z)
                    end
                end
            end
        end
    end

    @objective(model, Max, jury_bonus + commission_bonus)

    optimize!(model)

    if termination_status(model) != OPTIMAL && termination_status(model) != LOCALLY_SOLVED
        @warn "Solver status: $(termination_status(model))"
    end

    # Extract solution
    schedule = Dict{String,Any}[]
    for i in 1:num_tfes
        for s in 1:num_slots, r in 1:num_rooms
            if value(x[i, s, r]) > 0.5
                # Convert back to the legacy session encoding: (s-1) + (r-1)*12
                session_id = (s - 1) + (r - 1) * 12
                push!(schedule, Dict(
                    "code" => tfe_codes[i],
                    "session" => session_id,
                    "slot" => s - 1,
                    "room" => r - 1,
                    "commission" => tfe_commission[i],
                ))
                break
            end
        end
    end

    result = Dict(
        "status" => string(termination_status(model)),
        "objective" => objective_value(model),
        "schedule" => schedule,
    )

    open(output_file, "w") do io
        JSON.print(io, result, 2)
    end

    println("Solution written to $output_file")
    println("Status: $(termination_status(model))")
    println("Objective: $(objective_value(model))")
    println("Scheduled $(length(schedule)) TFEs")

    return result
end

if abspath(PROGRAM_FILE) == @__FILE__
    if length(ARGS) < 1
        println("Usage: julia solve.jl <input.json> [output.json]")
        exit(1)
    end
    input_file = ARGS[1]
    output_file = length(ARGS) >= 2 ? ARGS[2] : "solution.json"
    solve_tfe_schedule(input_file, output_file)
end
