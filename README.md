# RatchetVest

> On-chain vesting schedules. No spreadsheets. No trust. No surprises.

[![Clarity Version](https://img.shields.io/badge/Clarity-2.0-blue)](https://docs.stacks.co/clarity)
[![License: MIT](https://img.shields.io/badge/License-MIT-green)](LICENSE)
[![Status: Audit Ready](https://img.shields.io/badge/Status-Audit%20Ready-brightgreen)]()

## Overview

RatchetVest is a Clarity smart contract that enforces STX token vesting
schedules entirely on-chain. A grantor (employer, investor, or DAO treasury)
creates a schedule that locks a defined STX amount and releases it linearly
to a beneficiary after a configurable cliff period.

Block height is the sole time source — no oracles, no off-chain keepers,
no cron jobs. The beneficiary calls `withdraw` at any point to pull whatever
has vested since their last claim. The contract does the math.

The name "RatchetVest" reflects the one-directional nature of vesting:
tokens unlock progressively and cannot be re-locked once the cliff is passed —
a ratchet that only turns one way.

---

## Why RatchetVest?

Off-chain vesting agreements are promises. They depend on the grantor's
goodwill, the platform's continued operation, and legal enforcement mechanisms
that are slow, expensive, and jurisdiction-dependent.

RatchetVest replaces the promise with a contract:

- **Grantor cannot claw back** tokens once the cliff has passed
- **Beneficiary cannot accelerate** vesting beyond the defined schedule
- **No custodian** holds the funds — the contract is the escrow agent
- **Transparent and auditable** — anyone can verify a schedule on-chain
- **Pull-model withdrawals** — beneficiary controls when to claim; no push

---

## Features

- Cliff + linear vesting encoded in a single schedule record
- Beneficiary-driven withdrawal at any cadence (pull model)
- Grantor revocation permitted only before the cliff is reached
- Multiple independent schedules: any grantor can vest to any beneficiary
- Schedule auto-deleted on full withdrawal, recovering chain storage
- `preview-claimable` read-only function for off-chain UI integration
- Zero Clarity compiler warnings — `min` implemented as a private helper

---

## Architecture

RatchetVest uses a single map keyed by the `(grantor, beneficiary)` pair.
This means each grantor–beneficiary relationship holds exactly one active
schedule at a time. There are no global counters and no admin roles.

```
┌─────────────────────────────────────────────┐
│              RatchetVest Contract            │
├─────────────────────────────────────────────┤
│  schedules map                              │
│  key: { grantor: principal,                 │
│          beneficiary: principal }           │
│                                             │
│  value: { total-grant, claimed,             │
│            cliff-block, duration,           │
│            created-at }                     │
└─────────────────────────────────────────────┘
         ▲                    ▲
    create-schedule        withdraw / revoke
    (grantor calls)      (beneficiary / grantor)
```

Two private helpers do all the math:

- **`uint-min`** — returns the smaller of two uints (Clarity has no built-in
  `min` function; this replaces it cleanly)
- **`compute-vested`** — derives total vested amount from current block height
- **`compute-claimable`** — subtracts already-claimed to give net withdrawable

---

## Vesting Formula

Given a schedule with fields `cliff-block`, `duration`, and `total-grant`:

```
if block-height < cliff-block:
    vested = 0

else:
    elapsed = min(block-height - cliff-block, duration)
    vested  = (total-grant * elapsed) / duration

claimable = vested - claimed
```

**Example:** 1,000 STX grant, 144-block cliff (~1 day), 1,440-block duration
(~10 days of linear vesting after cliff).

| Block offset from cliff | Elapsed | Vested STX | Claimable (if no prior claims) |
|------------------------|---------|------------|-------------------------------|
| −10 (before cliff)     | —       | 0          | 0                             |
| 0 (at cliff)           | 0       | 0          | 0                             |
| 144 (10% through)      | 144     | 100        | 100                           |
| 720 (50% through)      | 720     | 500        | 500                           |
| 1440 (fully vested)    | 1440    | 1000       | 1000                          |
| 2000 (past duration)   | 1440*   | 1000       | 1000                          |

_*`uint-min` caps elapsed at `duration`, preventing over-vesting._

Integer division is used throughout; any remainder (dust) stays in the
contract until final withdrawal, at which point the full `total-grant`
is claimable regardless of rounding.

---

## Contract Storage

### `schedules` map

Key: `{ grantor: principal, beneficiary: principal }`

| Field         | Type   | Description                                          |
|---------------|--------|------------------------------------------------------|
| `total-grant` | `uint` | Total STX locked by the grantor                      |
| `claimed`     | `uint` | Cumulative STX already withdrawn by the beneficiary  |
| `cliff-block` | `uint` | Absolute block height at which vesting begins        |
| `duration`    | `uint` | Blocks after cliff over which full grant vests       |
| `created-at`  | `uint` | Block height when the schedule was created           |

The schedule record is deleted (via `map-delete`) when either:
- The beneficiary withdraws the final tranche (`claimed >= total-grant`)
- The grantor revokes before the cliff

---

## Function Reference

### `create-schedule`

```clarity
(create-schedule beneficiary total-grant cliff-blocks vest-duration)
→ (response bool uint)
```

Called by the **grantor**. Transfers `total-grant` STX to the contract and
registers the vesting schedule. `cliff-blocks` is a relative offset from the
current block; the contract stores the absolute `cliff-block` internally.

Guards: grantor ≠ beneficiary, `total-grant > 0`, `vest-duration > 0`,
no existing schedule for this `(grantor, beneficiary)` pair.

---

### `withdraw`

```clarity
(withdraw grantor)
→ (response bool uint)
```

Called by the **beneficiary**. Computes claimable amount at the current block,
transfers it to `tx-sender`, and updates the `claimed` field. If the full
grant is now claimed, the schedule record is deleted.

Returns `ERR-NOTHING-DUE` if called before the cliff or when no new tokens
have vested since the last withdrawal.

---

### `revoke`

```clarity
(revoke beneficiary)
→ (response bool uint)
```

Called by the **grantor**. Permanently cancels the schedule and returns all
locked STX to the grantor. Only callable while `block-height < cliff-block`.
Once vesting begins, this path is closed forever.

---

### `get-schedule` _(read-only)_

```clarity
(get-schedule grantor beneficiary)
→ (optional { total-grant, claimed, cliff-block, duration, created-at })
```

Returns the full schedule record or `none` if it does not exist.

---

### `preview-claimable` _(read-only)_

```clarity
(preview-claimable grantor beneficiary)
→ (response uint uint)
```

Returns the exact STX amount the beneficiary could withdraw right now.
Useful for front-end dashboards and off-chain monitoring scripts.

---

## Error Codes

| Constant             | Code   | Trigger Condition                                      |
|----------------------|--------|--------------------------------------------------------|
| `ERR-SAME-PRINCIPAL` | `u800` | Grantor and beneficiary are the same address           |
| `ERR-EXISTS`         | `u801` | A schedule already exists for this grantor–beneficiary |
| `ERR-NO-SCHEDULE`    | `u802` | No schedule found for the given key                    |
| `ERR-NOT-GRANTOR`    | `u803` | Reserved for future multi-schedule extensions          |
| `ERR-NOT-BENEFICIARY`| `u804` | Reserved for future transfer-of-rights feature         |
| `ERR-CLIFF-PASSED`   | `u805` | `revoke` called after cliff block was reached          |
| `ERR-NOTHING-DUE`    | `u806` | `withdraw` called with zero claimable amount           |
| `ERR-ZERO-PARAM`     | `u807` | `total-grant` or `vest-duration` supplied as zero      |
| `ERR-TRANSFER-FAIL`  | `u808` | Internal STX transfer returned an error                |

---

## Example Workflows

### Standard vesting — employee grant

```clarity
;; Employer vests 10,000 STX to a new hire
;; Cliff: ~30 days (4,320 blocks), Duration: ~1 year (52,560 blocks)
(contract-call? .ratchet-vest create-schedule
  'SP2EMPLOYEE...
  u10000000000
  u4320
  u52560)
;; → (ok true)

;; Six months after cliff — employee withdraws vested tokens
(contract-call? .ratchet-vest withdraw 'SP1EMPLOYER...)
;; → (ok true)  ~5,000 STX transferred

;; Check remaining claimable
(contract-call? .ratchet-vest preview-claimable
  'SP1EMPLOYER... 'SP2EMPLOYEE...)
;; → (ok u0)  — nothing new until more blocks pass
```

### Pre-cliff revocation — failed hire

```clarity
;; Employer created a schedule but the hire fell through before cliff
(contract-call? .ratchet-vest revoke 'SP2EMPLOYEE...)
;; → (ok true)  — full 10,000 STX returned to employer
;; Schedule record deleted; beneficiary has no further claim
```

---

## Security Considerations

**Cliff enforcement is absolute** — `revoke` checks `(< block-height cliff-block)`
at call time. Once the cliff block is mined, this condition can never be true
again. There is no admin override.

**No double-withdrawal** — the `claimed` field is updated before the transfer
in `withdraw`. Even if a beneficiary called `withdraw` in rapid succession,
each call recomputes from the updated `claimed` value.

**Auto-deletion prevents dust exploits** — once `claimed >= total-grant`, the
record is removed via `map-delete`. Subsequent `withdraw` calls return
`ERR-NO-SCHEDULE`, not zero.

**`uint-min` correctness** — without this helper, `(- block-height cliff-block)`
would overflow past `duration` in uint arithmetic, causing over-vesting.
The helper is a single `if` expression with no edge cases.

**No admin role** — there is no privileged address that can pause, modify, or
drain schedules. Each schedule is a bilateral relationship between its
grantor and beneficiary.

---

## Deployment

```bash
# Install Clarinet (if not already installed)
curl -L https://github.com/hirosystems/clarinet/releases/latest \
  /download/clarinet-linux-x64.tar.gz | tar xz

# Verify zero errors and zero warnings
clarinet check

# Deploy to testnet
clarinet deployments apply --testnet
```

---

## Testing

```bash
clarinet test
```

Recommended test scenarios:

- `withdraw` before cliff → expect `ERR-NOTHING-DUE`
- `withdraw` at exactly cliff block → expect `ERR-NOTHING-DUE` (elapsed = 0)
- `withdraw` at 50% of duration → expect ~50% of grant
- `withdraw` past full duration → expect 100% of grant, schedule deleted
- `revoke` before cliff → expect full refund
- `revoke` after cliff → expect `ERR-CLIFF-PASSED`
- Duplicate `create-schedule` → expect `ERR-EXISTS`
- Same principal as grantor and beneficiary → expect `ERR-SAME-PRINCIPAL`
- `preview-claimable` matches `withdraw` payout in same block

---

## Limitations

- One active schedule per `(grantor, beneficiary)` pair — a second grant
  requires the first to be fully claimed or revoked first
- Integer division means small grants with long durations may have rounding
  dust; this is released in the final `withdraw` call
- No partial revocation — revoke returns the full remaining grant, not a
  prorated amount

---

## Roadmap

- [ ] Multiple concurrent schedules per pair via nonce key
- [ ] Beneficiary address transfer (assign vesting rights to a new principal)
- [ ] Accelerated vesting trigger callable by grantor
- [ ] SIP-010 fungible token support beyond native STX
- [ ] Cliff-free schedules (set `cliff-blocks = u0` for immediate linear start)
