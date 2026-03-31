# TFE Scheduler — REST API Specification

This document describes the REST API that the new web application must provide so that the scheduling solver can **fetch input data** and **push back the computed schedule**.

## Overview

The workflow is:

1. The web app collects all TFE data (theses, jury members, availability, rooms, etc.)
2. The solver calls **GET /api/solver/input** to retrieve the data
3. The solver computes an optimal schedule
4. The solver calls **POST /api/solver/solution** to push the result back

---

## 1. GET `/api/solver/input`

Returns all the data needed by the solver in a single JSON payload.

### Response `200 OK`

```json
{
  "sessionDays": 3,
  "sessionRooms": 6,
  "reserveDay": 0,
  "openSlots": [true, true, true, true, true, true, true, true, true, true, true, true],
  "rooms": [
    { "id": 0, "name": "BARB 91" },
    { "id": 1, "name": "BARB 92" }
  ],
  "days": [
    { "index": 0, "date": "2026-06-15" },
    { "index": 1, "date": "2026-06-16" },
    { "index": 2, "date": "2026-06-17" }
  ],
  "juryMembers": [
    {
      "email": "john.doe@uclouvain.be",
      "name": "John",
      "lastName": "Doe",
      "affiliation": "EPL",
      "availability": [true, true, false, true, true, true, true, true, true, true, true, true]
    }
  ],
  "tfes": [
    {
      "code": "EPL-LINFO2990-2026-001",
      "title": "My Thesis Title",
      "commission": "INFO",
      "confidential": false,
      "advisors": ["john.doe@uclouvain.be"],
      "readers": ["jane.smith@uclouvain.be", "bob.jones@example.com"]
    }
  ],
  "fixed": [
    { "code": "EPL-LINFO2990-2026-001", "session": 5 }
  ],
  "banned": [
    { "slot": 3, "room": 0 }
  ]
}
```

### Field descriptions

| Field | Type | Description |
|---|---|---|
| `sessionDays` | int | Number of days for the defense sessions (typically 3) |
| `sessionRooms` | int | Number of parallel rooms |
| `reserveDay` | int | Day index (1-based) reserved as backup, 0 = none. TFEs should not be scheduled on that day unless necessary. |
| `openSlots` | bool[12] | Which of the 12 time slots are open for scheduling. There are 4 slots per day: `[D1_08h, D1_10h45, D1_14h, D1_16h45, D2_08h, ..., D3_16h45]`. |
| `rooms` | array | List of rooms with `id` (0-based index) and `name`. |
| `days` | array | List of days with `index` (0-based) and `date` (ISO 8601). |
| `juryMembers` | array | All jury members involved in at least one TFE (see below). |
| `tfes` | array | All TFEs to schedule (see below). |
| `fixed` | array | TFEs already assigned to a session that must not be moved. |
| `banned` | array | (slot, room) pairs where no TFE may be placed. |

#### `juryMembers[i]`

| Field | Type | Description |
|---|---|---|
| `email` | string | Unique identifier for the jury member |
| `name` | string | First name |
| `lastName` | string | Last name |
| `affiliation` | string | One of `"EPL"`, `"UCL (outside EPL)"`, `"Other"` |
| `availability` | bool[12] | `true` if the member is available for that time slot. Same indexing as `openSlots`. |

#### `tfes[i]`

| Field | Type | Description |
|---|---|---|
| `code` | string | Unique thesis code (e.g. `"EPL-LINFO2990-2026-001"`) |
| `title` | string | Thesis title |
| `commission` | string | Commission code (e.g. `"INFO"`, `"ELEC"`, `"MAP"`, ...) |
| `confidential` | bool | Whether the defense is confidential (may affect room assignment) |
| `advisors` | string[] | Emails of advisors (promoteurs). References `juryMembers[].email`. |
| `readers` | string[] | Emails of readers (lecteurs). References `juryMembers[].email`. |

#### `fixed[i]`

| Field | Type | Description |
|---|---|---|
| `code` | string | TFE code |
| `session` | int | Session number using the encoding: `slot_index + room_index * 12` (0-based). For example, session `14` means slot 2 (Day 1, 14h00) in room 1. |

#### `banned[i]`

| Field | Type | Description |
|---|---|---|
| `slot` | int | Time slot index (0–11) |
| `room` | int | Room index (0-based) |

### Session/slot encoding

There are `sessionDays * 4` = 12 time slots (indexed 0–11):

| Slot | Day | Time |
|------|-----|------|
| 0 | Day 1 | 08:00–10:30 |
| 1 | Day 1 | 10:45–13:15 |
| 2 | Day 1 | 14:00–16:30 |
| 3 | Day 1 | 16:45–19:15 |
| 4 | Day 2 | 08:00–10:30 |
| 5 | Day 2 | 10:45–13:15 |
| 6 | Day 2 | 14:00–16:30 |
| 7 | Day 2 | 16:45–19:15 |
| 8 | Day 3 | 08:00–10:30 |
| 9 | Day 3 | 10:45–13:15 |
| 10 | Day 3 | 14:00–16:30 |
| 11 | Day 3 | 16:45–19:15 |

The legacy **session number** combines slot and room: `session = slot_index + room_index * 12`.

---

## 2. POST `/api/solver/solution`

Pushes the computed schedule back to the web application.

### Request body

```json
{
  "status": "OPTIMAL",
  "objective": 42.0,
  "schedule": [
    {
      "code": "EPL-LINFO2990-2026-001",
      "session": 5,
      "slot": 5,
      "room": 0
    },
    {
      "code": "EPL-LELEC2990-2026-003",
      "session": 14,
      "slot": 2,
      "room": 1
    }
  ]
}
```

### Field descriptions

| Field | Type | Description |
|---|---|---|
| `status` | string | Solver termination status: `"OPTIMAL"`, `"FEASIBLE"`, `"INFEASIBLE"`, `"TIME_LIMIT"`, etc. |
| `objective` | float | Objective function value (higher is better). |
| `schedule` | array | One entry per TFE with the assigned session. |

#### `schedule[i]`

| Field | Type | Description |
|---|---|---|
| `code` | string | TFE code (must match a code from the input) |
| `session` | int | Legacy session number (`slot + room * 12`) — for backward compatibility |
| `slot` | int | Time slot index (0–11) |
| `room` | int | Room index (0-based) |

### Response

- `200 OK` — schedule accepted and saved
- `400 Bad Request` — validation error (e.g., unknown TFE code, conflicting assignments)
- `409 Conflict` — input data has changed since the solver fetched it; solver should re-fetch and re-solve

### Validation

The web app should validate the solution before saving:

1. Every TFE code in the schedule exists in the database
2. No duplicate TFE codes
3. No (slot, room) has more than 3 TFEs
4. No jury member is assigned to two different rooms in the same slot

If validation fails, return `400` with a JSON body:

```json
{
  "error": "validation_failed",
  "details": [
    "Jury member john.doe@uclouvain.be has conflicts in slot 2 (rooms 0 and 1)",
    "Slot 3, room 0 has 4 TFEs (max 3)"
  ]
}
```

---

## 3. GET `/api/solver/status` (optional)

Returns whether the system is ready for solving (all data collected, jury availabilities submitted, etc.).

### Response `200 OK`

```json
{
  "ready": true,
  "tfeCount": 120,
  "juryCount": 85,
  "missingAvailability": ["alice@example.com"],
  "unvalidatedTfes": ["EPL-LINFO2990-2026-099"]
}
```

---

## Constraints enforced by the solver

For reference, these are the constraints the solver enforces. The input data must be sufficient to express all of them.

### Hard constraints (must be satisfied)

1. **Assignment**: every TFE is assigned to exactly one (slot, room)
2. **Capacity**: at most 3 TFEs per (slot, room)
3. **Availability**: a TFE can only be placed in a slot where **all** its jury members are available
4. **No parallel conflicts**: a jury member cannot be in two different rooms at the same slot
5. **Closed slots**: TFEs cannot be placed in closed time slots
6. **Fixed assignments**: pre-assigned TFEs must keep their assignment
7. **Banned pairs**: certain (slot, room) combinations are forbidden

### Soft objectives (maximized)

1. **Common jury grouping** (weight: 10): if two TFEs share a jury member, prefer placing them in the same (slot, room) so the member doesn't need to move between rooms
2. **Commission grouping** (weight: 1): prefer placing TFEs of the same commission in the same room for organizational consistency

---

## Authentication

All endpoints should require authentication via a Bearer token or API key:

```
Authorization: Bearer <token>
```

The token is shared between the web app and the solver deployment.

---

## Example workflow

```bash
# 1. Fetch input
curl -H "Authorization: Bearer $TOKEN" \
     https://app.example.com/api/solver/input > input.json

# 2. Run solver
julia solve.jl input.json solution.json

# 3. Push solution
curl -X POST \
     -H "Authorization: Bearer $TOKEN" \
     -H "Content-Type: application/json" \
     -d @solution.json \
     https://app.example.com/api/solver/solution
```
