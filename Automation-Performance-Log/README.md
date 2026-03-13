# Auto-Task-Auditor

A Clarity smart contract on the Stacks blockchain for tracking automation task execution, performance metrics, and efficiency scoring. Task owners and their delegates can register tasks, log runs, record outcomes, and query aggregated performance data on-chain.

---

## Table of Contents

- [Overview](#overview)
- [Constants](#constants)
- [Error Codes](#error-codes)
- [Data Structures](#data-structures)
- [Public Functions](#public-functions)
- [Admin Functions](#admin-functions)
- [Read-Only Functions](#read-only-functions)
- [Efficiency Scoring](#efficiency-scoring)
- [Delegation Model](#delegation-model)
- [Reward Ledger](#reward-ledger)
- [Usage Flow](#usage-flow)
- [Security Considerations](#security-considerations)

---

## Overview

Auto-Task-Auditor provides a permissioned on-chain audit trail for automated tasks. Each task is associated with an owner, a benchmark duration, and a reward-points value. Runs are opened with `start-run` and closed with either `complete-run` or `fail-run`. The contract maintains per-task metrics (total runs, success rate, best/worst duration, efficiency rating) and per-principal reward ledgers, as well as global category-level statistics.

---

## Constants

| Constant | Value | Description |
|---|---|---|
| `MAX-TASK-NAME-LEN` | 64 | Maximum characters in a task name |
| `MAX-DESCRIPTION-LEN` | 256 | Maximum characters in a task description |
| `MAX-CATEGORY-LEN` | 32 | Maximum characters in a category label |
| `MAX-TASKS-PER-OWNER` | 100 | Maximum tasks a single principal may register |
| `EFFICIENCY-PRECISION` | 1000 | Fixed-point precision divisor for efficiency scores |
| `MAX-BENCHMARK-DURATION` | 86400 | Maximum benchmark duration (blocks) |
| `MAX-REWARD-POINTS` | 10000 | Maximum reward points assignable per run |

---

## Error Codes

| Constant | Code | Meaning |
|---|---|---|
| `ERR-NOT-AUTHORIZED` | u100 | Caller is not the owner, delegate, or contract owner |
| `ERR-TASK-NOT-FOUND` | u101 | Task ID does not exist |
| `ERR-TASK-ALREADY-EXISTS` | u102 | A task with the same name already exists for this owner |
| `ERR-TASK-INACTIVE` | u103 | Task is deactivated or paused |
| `ERR-TASK-ALREADY-RUNNING` | u104 | A run is already in progress for this task |
| `ERR-NO-ACTIVE-RUN` | u105 | No run is currently in progress |
| `ERR-INVALID-TASK-NAME` | u106 | Task name is empty or exceeds maximum length |
| `ERR-INVALID-DESCRIPTION` | u107 | Description is empty or exceeds maximum length |
| `ERR-INVALID-CATEGORY` | u108 | Category is empty or exceeds maximum length |
| `ERR-INVALID-BENCHMARK` | u109 | Benchmark duration is zero or exceeds maximum |
| `ERR-INVALID-REWARD-POINTS` | u110 | Reward points exceed maximum |
| `ERR-TASK-LIMIT-REACHED` | u111 | Owner has reached the 100-task limit |
| `ERR-ALREADY-PAUSED` | u112 | Task is already paused |
| `ERR-NOT-PAUSED` | u113 | Task is not paused |
| `ERR-ZERO-DURATION` | u114 | Completed run duration must be greater than zero |
| `ERR-CONTRACT-PAUSED` | u115 | Contract is globally paused by the owner |
| `ERR-INVALID-THRESHOLD` | u116 | Efficiency thresholds are invalid or not ordered correctly |
| `ERR-RUN-NOT-FOUND` | u117 | Run ID does not exist in task-runs map |
| `ERR-SELF-DELEGATION` | u118 | A principal cannot delegate to themselves |
| `ERR-OVERFLOW` | u119 | Accumulating the new duration would overflow total-duration |
| `ERR-INVALID-PRINCIPAL` | u120 | Supplied principal is not permitted in this context |

---

## Data Structures

### tasks

Keyed by `{ task-id: uint }`.

| Field | Type | Description |
|---|---|---|
| `owner` | principal | Registering principal |
| `task-name` | string-ascii 64 | Human-readable task name |
| `description` | string-ascii 256 | Task description |
| `category` | string-ascii 32 | Category label for grouping |
| `is-active` | bool | False once deactivated; irreversible |
| `is-paused` | bool | Temporarily prevents new runs |
| `benchmark-duration` | uint | Expected run duration (in blocks) |
| `reward-points-per-run` | uint | Points awarded per successful run |
| `total-runs` | uint | Total runs started and closed |
| `successful-runs` | uint | Runs closed with `complete-run` |
| `failed-runs` | uint | Runs closed with `fail-run` |
| `total-duration` | uint | Cumulative duration of all successful runs |
| `best-duration` | uint | Shortest successful run duration |
| `worst-duration` | uint | Longest successful run duration |
| `current-run-id` | optional uint | Run ID if a run is in progress |
| `registered-at` | uint | Block height at registration |
| `last-run-at` | uint | Block height when the last run was started |

### task-runs

Keyed by `{ run-id: uint }`.

| Field | Type | Description |
|---|---|---|
| `task-id` | uint | Associated task |
| `executor` | principal | Principal who called `start-run` |
| `started-at` | uint | Block height when run began |
| `completed-at` | uint | Block height when run closed (0 if still running) |
| `duration` | uint | Duration passed to `complete-run` (0 if failed or running) |
| `status` | string-ascii 16 | `"running"`, `"completed"`, or `"failed"` |
| `efficiency-score` | uint | Computed score relative to benchmark |
| `error-code` | optional uint | Caller-supplied error code on failure |

### efficiency-thresholds

Keyed by `{ task-id: uint }`. Defaults are set at registration.

| Field | Default Formula | Description |
|---|---|---|
| `excellent-threshold` | `EFFICIENCY-PRECISION * 2` | Score to be rated "excellent" |
| `good-threshold` | `(EFFICIENCY-PRECISION * 3) / 4` | Score to be rated "good" |
| `poor-threshold` | `EFFICIENCY-PRECISION / 2` | Score to be rated "fair"; below this is "poor" |

### operator-delegates

Keyed by `{ owner: principal, delegate: principal }`.

| Field | Type | Description |
|---|---|---|
| `authorized` | bool | Whether delegation is active |
| `granted-at` | uint | Block height when delegation was granted |

### principal-reward-ledger

Keyed by `{ principal: principal }`.

| Field | Type | Description |
|---|---|---|
| `total-points` | uint | Cumulative reward points earned |
| `lifetime-runs` | uint | Total run closures (success or failure) |
| `lifetime-successes` | uint | Total successful run closures |

### global-category-stats

Keyed by `{ category: string-ascii 32 }`.

| Field | Type | Description |
|---|---|---|
| `total-tasks` | uint | Tasks registered under this category |
| `total-runs` | uint | Total runs across all tasks in category |
| `total-successes` | uint | Successful runs across all tasks in category |

---

## Public Functions

### register-task

```
(register-task
  (task-name (string-ascii 64))
  (description (string-ascii 256))
  (category (string-ascii 32))
  (benchmark-duration uint)
  (reward-points-per-run uint)
)
```

Registers a new task under `tx-sender`. Assigns a globally unique `task-id`, initializes default efficiency thresholds, and increments the category task count.

Returns `(ok uint)` with the new task ID.

Fails with `ERR-TASK-ALREADY-EXISTS` if the same owner already has a task with the same name. Fails with `ERR-TASK-LIMIT-REACHED` if the owner already has 100 tasks.

---

### start-run

```
(start-run (task-id uint))
```

Opens a new run for the given task. Creates a `task-runs` entry with status `"running"` and records the current block height as `started-at`. Updates `current-run-id` on the task.

Returns `(ok uint)` with the new run ID.

Requires the task to be active, not paused, and to have no run currently in progress. Caller must be the owner or an authorized delegate.

---

### complete-run

```
(complete-run (task-id uint) (actual-duration uint))
```

Closes the active run as successful. Computes an efficiency score, updates all task metrics (total runs, successful runs, total/best/worst duration), increments the global completed counter, updates category stats, and credits the executor's reward ledger.

Returns `(ok { run-id: uint, efficiency-score: uint, reward-points: uint })`.

`actual-duration` must be greater than zero. An overflow guard ensures `total-duration` cannot exceed the uint maximum. Caller must be the owner or an authorized delegate.

---

### fail-run

```
(fail-run (task-id uint) (error-code uint))
```

Closes the active run as failed. Sets status to `"failed"` and stores the caller-supplied `error-code`. Increments the global failed counter and updates category stats. No reward points are credited.

Returns `(ok uint)` with the run ID.

Caller must be the owner or an authorized delegate. Task must be active with a run in progress.

---

### pause-task

```
(pause-task (task-id uint))
```

Sets `is-paused` to `true` on the task. Paused tasks reject new `start-run` calls. Does not affect any run already in progress.

Returns `(ok true)`.

Caller must be the owner or an authorized delegate. Task must be active and not already paused.

---

### resume-task

```
(resume-task (task-id uint))
```

Clears the `is-paused` flag, allowing new runs to be started.

Returns `(ok true)`.

Caller must be the owner or an authorized delegate. Task must be active and currently paused.

---

### deactivate-task

```
(deactivate-task (task-id uint))
```

Permanently deactivates a task and clears any in-progress run reference. Deactivation is irreversible; no further runs, pauses, or updates are permitted after this point.

Returns `(ok true)`.

Only the task owner (not a delegate) may call this function.

---

### update-benchmark-duration

```
(update-benchmark-duration (task-id uint) (new-benchmark uint))
```

Replaces the benchmark duration used for future efficiency score calculations. Does not retroactively affect existing run records.

Returns `(ok true)`.

Only the task owner may call this function. Task must be active.

---

### set-efficiency-thresholds

```
(set-efficiency-thresholds
  (task-id uint)
  (excellent-threshold uint)
  (good-threshold uint)
  (poor-threshold uint)
)
```

Overrides the default efficiency thresholds for the given task. Thresholds must be strictly ordered: `excellent > good > poor > 0`.

Returns `(ok true)`.

Only the task owner may call this function.

---

### grant-operator-delegate

```
(grant-operator-delegate (delegate principal))
```

Authorizes `delegate` to call `start-run`, `complete-run`, `fail-run`, `pause-task`, and `resume-task` on behalf of `tx-sender`.

Returns `(ok true)`.

A principal cannot delegate to themselves.

---

### revoke-operator-delegate

```
(revoke-operator-delegate (delegate principal))
```

Revokes an existing delegation by setting `authorized` to `false`. The contract owner principal cannot be revoked as a delegate.

Returns `(ok true)`.

The delegation entry must already be authorized. A principal cannot revoke themselves.

---

### update-task-description

```
(update-task-description (task-id uint) (new-description (string-ascii 256)))
```

Replaces the description field on an active task.

Returns `(ok true)`.

Only the task owner may call this function. Task must be active.

---

## Admin Functions

### set-contract-pause

```
(set-contract-pause (paused bool))
```

Globally pauses or unpauses all state-mutating functions (except `deactivate-task`). When paused, all public functions that modify state will return `ERR-CONTRACT-PAUSED`.

Only callable by the deploying principal (`CONTRACT-OWNER`).

---

## Read-Only Functions

| Function | Parameters | Returns |
|---|---|---|
| `get-task` | `task-id uint` | `(optional task-tuple)` |
| `get-run` | `run-id uint` | `(optional run-tuple)` |
| `get-task-efficiency-thresholds` | `task-id uint` | `(optional threshold-tuple)` |
| `get-owner-task-count` | `owner principal` | `uint` |
| `get-owner-task-at-index` | `owner principal, index uint` | `(optional { task-id: uint })` |
| `get-task-by-name` | `owner principal, task-name string-ascii 64` | `(optional { task-id: uint })` |
| `get-category-stats` | `category string-ascii 32` | `(optional category-stats-tuple)` |
| `get-principal-rewards` | `user principal` | `reward-tuple` |
| `get-delegate-status` | `owner principal, delegate principal` | `bool` |
| `get-contract-stats` | none | `contract-stats-tuple` |
| `get-task-performance-summary` | `task-id uint` | `(optional summary-tuple)` |
| `compute-task-success-rate` | `task-id uint` | `uint` (scaled by EFFICIENCY-PRECISION) |
| `compute-task-average-duration` | `task-id uint` | `uint` |
| `get-efficiency-rating` | `task-id uint` | `string-ascii` |

`get-efficiency-rating` returns one of: `"excellent"`, `"good"`, `"fair"`, `"poor"`, `"no-data"`, `"no-thresholds"`, or `"not-found"`.

`compute-task-success-rate` returns a value scaled by `EFFICIENCY-PRECISION` (1000). A return value of `750` represents a 75.0% success rate.

---

## Efficiency Scoring

The efficiency score for a run is computed as:

```
score = (benchmark-duration * EFFICIENCY-PRECISION) / actual-duration
```

A score equal to `EFFICIENCY-PRECISION` (1000) means the run exactly matched the benchmark. A score above 1000 means the run finished faster than the benchmark. The score is capped at `2 * EFFICIENCY-PRECISION` (2000) to prevent extreme outliers from distorting averages.

If either duration value is zero, the score is zero.

Default thresholds set at registration time:

| Rating | Condition |
|---|---|
| excellent | score >= 2000 |
| good | score >= 750 |
| fair | score >= 500 |
| poor | score < 500 |

These can be overridden per task using `set-efficiency-thresholds`.

---

## Delegation Model

An owner may authorize one or more delegates via `grant-operator-delegate`. Delegates may call `start-run`, `complete-run`, `fail-run`, `pause-task`, and `resume-task`. They may not call `deactivate-task`, `update-benchmark-duration`, `set-efficiency-thresholds`, or `update-task-description`. Delegation is scoped to the owner-delegate pair; it does not cascade.

Delegation is revoked with `revoke-operator-delegate`. Revocation sets the `authorized` flag to false and resets `granted-at` to zero. The contract owner principal is exempt from being revoked.

---

## Reward Ledger

Each time a run is successfully completed, the executor's `principal-reward-ledger` entry is updated with the task's `reward-points-per-run` value and incremented run and success counters. Failed runs increment the lifetime-runs counter without awarding points. The ledger is cumulative across all tasks and is not task-scoped.

Query a principal's ledger with `get-principal-rewards`.

---