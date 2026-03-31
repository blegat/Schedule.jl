using Test
using Schedule
using JSON

@testset "Schedule.jl" begin
    @testset "Basic scheduling — 4 TFEs, 2 rooms, no conflicts" begin
        data = Dict(
            "sessionDays" => 3,
            "sessionRooms" => 2,
            "reserveDay" => 0,
            "advisors" => [
                Dict("email" => "alice@ucl.be", "disponibilities" => ones(Bool, 12)),
                Dict("email" => "bob@ucl.be",   "disponibilities" => ones(Bool, 12)),
            ],
            "readers" => [
                Dict("email" => "carol@ucl.be", "disponibilities" => ones(Bool, 12)),
                Dict("email" => "dave@ucl.be",  "disponibilities" => ones(Bool, 12)),
            ],
            "tfes" => [
                Dict("code" => "TFE-001", "commission" => "INFO",
                     "advisors" => [Dict("email" => "alice@ucl.be")],
                     "readers"  => [Dict("email" => "carol@ucl.be")]),
                Dict("code" => "TFE-002", "commission" => "INFO",
                     "advisors" => [Dict("email" => "alice@ucl.be")],
                     "readers"  => [Dict("email" => "dave@ucl.be")]),
                Dict("code" => "TFE-003", "commission" => "ELEC",
                     "advisors" => [Dict("email" => "bob@ucl.be")],
                     "readers"  => [Dict("email" => "carol@ucl.be")]),
                Dict("code" => "TFE-004", "commission" => "ELEC",
                     "advisors" => [Dict("email" => "bob@ucl.be")],
                     "readers"  => [Dict("email" => "dave@ucl.be")]),
            ],
            "fixed" => [],
            "banned" => [],
        )

        result = Schedule.solve_tfe_schedule(data)

        @test result["status"] == "OPTIMAL"
        @test length(result["schedule"]) == 4

        codes = Set(e["code"] for e in result["schedule"])
        @test codes == Set(["TFE-001", "TFE-002", "TFE-003", "TFE-004"])

        # All sessions should be valid
        for entry in result["schedule"]
            @test 0 <= entry["slot"] <= 11
            @test 0 <= entry["room"] <= 1
            @test entry["session"] == entry["slot"] + entry["room"] * 12
        end
    end

    @testset "Availability constraints respected" begin
        # Advisor alice is only available in slots 0-3 (day 1)
        alice_avail = [true, true, true, true, false, false, false, false, false, false, false, false]
        data = Dict(
            "sessionDays" => 3,
            "sessionRooms" => 1,
            "reserveDay" => 0,
            "advisors" => [
                Dict("email" => "alice@ucl.be", "disponibilities" => alice_avail),
            ],
            "readers" => [
                Dict("email" => "bob@ucl.be", "disponibilities" => ones(Bool, 12)),
            ],
            "tfes" => [
                Dict("code" => "TFE-001", "commission" => "INFO",
                     "advisors" => [Dict("email" => "alice@ucl.be")],
                     "readers"  => [Dict("email" => "bob@ucl.be")]),
                Dict("code" => "TFE-002", "commission" => "INFO",
                     "advisors" => [Dict("email" => "alice@ucl.be")],
                     "readers"  => [Dict("email" => "bob@ucl.be")]),
            ],
            "fixed" => [],
            "banned" => [],
        )

        result = Schedule.solve_tfe_schedule(data)

        @test result["status"] == "OPTIMAL"
        for entry in result["schedule"]
            @test entry["slot"] in 0:3  # Only day 1 slots
        end
    end

    @testset "No parallel jury conflicts" begin
        # carol is reader for both TFEs — they must not be in different rooms at the same slot
        data = Dict(
            "sessionDays" => 3,
            "sessionRooms" => 2,
            "reserveDay" => 0,
            "advisors" => [
                Dict("email" => "alice@ucl.be", "disponibilities" => ones(Bool, 12)),
                Dict("email" => "bob@ucl.be",   "disponibilities" => ones(Bool, 12)),
            ],
            "readers" => [
                Dict("email" => "carol@ucl.be", "disponibilities" => ones(Bool, 12)),
            ],
            "tfes" => [
                Dict("code" => "TFE-001", "commission" => "INFO",
                     "advisors" => [Dict("email" => "alice@ucl.be")],
                     "readers"  => [Dict("email" => "carol@ucl.be")]),
                Dict("code" => "TFE-002", "commission" => "ELEC",
                     "advisors" => [Dict("email" => "bob@ucl.be")],
                     "readers"  => [Dict("email" => "carol@ucl.be")]),
            ],
            "fixed" => [],
            "banned" => [],
        )

        result = Schedule.solve_tfe_schedule(data)

        @test result["status"] == "OPTIMAL"
        entries = result["schedule"]
        e1 = first(e for e in entries if e["code"] == "TFE-001")
        e2 = first(e for e in entries if e["code"] == "TFE-002")
        # If same slot, must be same room (carol can't be in two rooms)
        if e1["slot"] == e2["slot"]
            @test e1["room"] == e2["room"]
        end
    end

    @testset "Fixed assignments preserved" begin
        data = Dict(
            "sessionDays" => 3,
            "sessionRooms" => 2,
            "reserveDay" => 0,
            "advisors" => [
                Dict("email" => "alice@ucl.be", "disponibilities" => ones(Bool, 12)),
            ],
            "readers" => [
                Dict("email" => "bob@ucl.be", "disponibilities" => ones(Bool, 12)),
            ],
            "tfes" => [
                Dict("code" => "TFE-001", "commission" => "INFO",
                     "advisors" => [Dict("email" => "alice@ucl.be")],
                     "readers"  => [Dict("email" => "bob@ucl.be")]),
                Dict("code" => "TFE-002", "commission" => "INFO",
                     "advisors" => [Dict("email" => "alice@ucl.be")],
                     "readers"  => [Dict("email" => "bob@ucl.be")]),
            ],
            # Fix TFE-001 to session 14 = slot 2, room 1
            "fixed" => [Dict("code" => "TFE-001", "session" => 14)],
            "banned" => [],
        )

        result = Schedule.solve_tfe_schedule(data)

        @test result["status"] == "OPTIMAL"
        e1 = first(e for e in result["schedule"] if e["code"] == "TFE-001")
        @test e1["session"] == 14
        @test e1["slot"] == 2
        @test e1["room"] == 1
    end

    @testset "Capacity limit — max 3 TFEs per (slot, room)" begin
        # 4 TFEs, 1 room, all jury available only in slot 0
        avail = [true, false, false, false, false, false, false, false, false, false, false, false]
        data = Dict(
            "sessionDays" => 3,
            "sessionRooms" => 1,
            "reserveDay" => 0,
            "advisors" => [
                Dict("email" => "a$(i)@ucl.be", "disponibilities" => avail) for i in 1:4
            ],
            "readers" => [
                Dict("email" => "r@ucl.be", "disponibilities" => ones(Bool, 12)),
            ],
            "tfes" => [
                Dict("code" => "TFE-00$i", "commission" => "INFO",
                     "advisors" => [Dict("email" => "a$(i)@ucl.be")],
                     "readers"  => [Dict("email" => "r@ucl.be")])
                for i in 1:4
            ],
            "fixed" => [],
            "banned" => [],
        )

        # 4 TFEs forced into slot 0 with 1 room (capacity 3) — infeasible
        result = Schedule.solve_tfe_schedule(data)
        @test result["status"] == "INFEASIBLE"
    end

    @testset "Commission grouping objective" begin
        # 4 TFEs: 2 INFO, 2 ELEC, 2 rooms, all available everywhere
        # Solver should group same commission in same room
        data = Dict(
            "sessionDays" => 3,
            "sessionRooms" => 2,
            "reserveDay" => 0,
            "advisors" => [
                Dict("email" => "a$(i)@ucl.be", "disponibilities" => ones(Bool, 12)) for i in 1:4
            ],
            "readers" => [
                Dict("email" => "r$(i)@ucl.be", "disponibilities" => ones(Bool, 12)) for i in 1:4
            ],
            "tfes" => [
                Dict("code" => "TFE-001", "commission" => "INFO",
                     "advisors" => [Dict("email" => "a1@ucl.be")],
                     "readers"  => [Dict("email" => "r1@ucl.be")]),
                Dict("code" => "TFE-002", "commission" => "INFO",
                     "advisors" => [Dict("email" => "a2@ucl.be")],
                     "readers"  => [Dict("email" => "r2@ucl.be")]),
                Dict("code" => "TFE-003", "commission" => "ELEC",
                     "advisors" => [Dict("email" => "a3@ucl.be")],
                     "readers"  => [Dict("email" => "r3@ucl.be")]),
                Dict("code" => "TFE-004", "commission" => "ELEC",
                     "advisors" => [Dict("email" => "a4@ucl.be")],
                     "readers"  => [Dict("email" => "r4@ucl.be")]),
            ],
            "fixed" => [],
            "banned" => [],
        )

        result = Schedule.solve_tfe_schedule(data)

        @test result["status"] == "OPTIMAL"
        info_rooms = Set(e["room"] for e in result["schedule"] if e["commission"] == "INFO")
        elec_rooms = Set(e["room"] for e in result["schedule"] if e["commission"] == "ELEC")
        # Each commission should be grouped in a single room
        @test length(info_rooms) == 1
        @test length(elec_rooms) == 1
    end

    @testset "File I/O round-trip" begin
        data = Dict(
            "sessionDays" => 3,
            "sessionRooms" => 1,
            "reserveDay" => 0,
            "advisors" => [
                Dict("email" => "alice@ucl.be", "disponibilities" => ones(Bool, 12)),
            ],
            "readers" => [
                Dict("email" => "bob@ucl.be", "disponibilities" => ones(Bool, 12)),
            ],
            "tfes" => [
                Dict("code" => "TFE-001", "commission" => "INFO",
                     "advisors" => [Dict("email" => "alice@ucl.be")],
                     "readers"  => [Dict("email" => "bob@ucl.be")]),
            ],
            "fixed" => [],
            "banned" => [],
        )

        mktempdir() do dir
            input_file = joinpath(dir, "input.json")
            output_file = joinpath(dir, "output.json")
            open(input_file, "w") do io
                JSON.print(io, data)
            end

            result = Schedule.solve_tfe_schedule(input_file, output_file)

            @test isfile(output_file)
            parsed = JSON.parsefile(output_file)
            @test parsed["status"] == "OPTIMAL"
            @test length(parsed["schedule"]) == 1
            @test parsed["schedule"][1]["code"] == "TFE-001"
        end
    end
end
