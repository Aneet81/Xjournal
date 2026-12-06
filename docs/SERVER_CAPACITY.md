# SELF TALK local server capacity

**Document purpose:** Records the tested workloads, local capacity findings, and the limits of the evidence.

The December 6, 2026 investigation started from GitHub main at `cfc8198bed844d113965ccbd41f08b6b504c23a4`. The [owner's reference](https://docs.google.com/document/d/1spVSC7nXPh99vujVbt1qnzXmbWmzbk_DEZWoIwSAVgw/edit) supplied the questions. [Status](STATUS.md#current-delivery-baseline) owns delivery state.

## Operating limits

The service deliberately admits up to 16 unique active or starting calls per primary process. The SQL layer allows one unfinished call per owner and holds up to 600 seconds per owner from a shared 18,000-second UTC-day allowance. Starting with a fresh full allowance, 30 full 600-second reservations would consume the shared pool. Actual admission depends on seconds already spent or held, time to UTC midnight and unresolved usage. New calls require a healthy independent watchdog. The current policy and measured machine headroom are distinct constraints.

Two SQL operations for different calls can still wait on the same database advisory lock. The fixed lock serializes voice allowance reservations, updates and settlement so competing callers cannot spend the same seconds. Background journal work starts at most one claim attempt per five-second primary tick and permits up to four in-flight jobs. Different owners can have work in progress simultaneously. These mechanisms are separate from the other scheduled embedding and HWMT analysis workers.

The first failed trial exposed a supervisor admission bug. Two out of 16 simultaneous setup requests received an error because some requests had already created monitors but were counted again as pending. The fix counts the union of active monitors and unfinished setups, preserving the 16-call ceiling and holding a slot through early sideband termination until setup also finishes.

## Workload and pass criteria

| Synthetic accounts | Held voice calls | Authenticated status requests/sec | Steady interval |
| ---: | ---: | ---: | ---: |
| 25 | 4 | 10 | 5 s |
| 100 | 8 | 25 | 8 s |
| 1,000 | 16 | 50 | 20 s |
| 1,000 | 16 | 50 | 20 s with 150 ms added to each day read |

Each active call performs one `get_day` request in each two-second wave. The high profiles also offer 32 extra call setups while all slots are occupied. All normal requests must succeed, return the correct synthetic owner's record and achieve at least 95% of the offered rate. The 95th percentile must stay below two seconds for setup, refusal and close, 500 ms for authenticated status, and one second for a day read. Event-loop p95 must stay within 100 ms and combined Node memory within 384 MiB. A foreign End and invalid bearer must fail. Calls must end without extra provider starts and with zero remaining monitors or sockets. The generator stops if it has 100 outstanding status requests.

The fresh PostgreSQL mix overlaps eight live calls, 24 lookups, client heartbeats and six post-call organization jobs. The provider fixture waits six seconds per job. A real schema-4 checkpoint precedes work submission. The pass criteria are correct owner-specific day results, denied foreign job access, exactly six provider dispatches and six matching retained results despite a duplicate submit and lost SQL acknowledgments, preservation of all 20 checkpoints, no unfinished calls or unsettled reservations, and completion within 45 seconds. A separate primary-process interruption tests existing orphan recovery under four concurrent calls. The script advances the stale-heartbeat age locally and invokes one watchdog tick per orphan so the test measures recovery correctness without claiming real failover timing.

## Measured results

Two runs on one Apple Silicon macOS machine used Node 26.13.0 and the checked-in WebSocket library. The client, handlers, gateway and simulated dependencies share the Node process in these results. CPU is average use as a percentage of one logical core and memory is sampled process resident memory. P95 means 95% of observations were at or below the reported time.

| Account population / held calls | Status requests/sec | Setup p95 | Status p95 | Day read p95 | CPU | Peak memory |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 25 / 4 | 10.2 | 53–54 ms | 9–13 ms | 37–38 ms | 13–16% | 124 MiB |
| 100 / 8 | 25 | 45 ms | 8–9 ms | 35–40 ms | 15% | 159–176 MiB |
| 1,000 / 16 | 50 | 61 ms | 5–7 ms | 48–53 ms | 21–24% | 223–227 MiB |
| 1,000 / 16 with slow reads | 50 | 57–59 ms | 5 ms | 193–198 ms | 18–19% | 217–251 MiB |

Each top trial completed 1,000 successful status requests and 160 successful voice tool reads. The requests rotated through 1,000 identities over the interval. Each 32-attempt overflow burst was refused without a new reservation or provider session. Refusal p95 was 51–65 ms across the four top trials, and close p95 was 20–40 ms. Event-loop p95 stayed at 21–22 ms. A dropped sideband reattached for closure. Graceful drain cleared the last call, and new admission failed when the primary was offline. No remaining monitors or sockets were observed. Each top trial moved about 1.12 MB of counted application payloads across the workload, including setup and cleanup. That is roughly 56 kB/s averaged over the 20-second trial, with the measurement exclusions below.

In the native PostgreSQL 17.11 trial, all six jobs completed and all 20 checkpoints retained the same payload fingerprint. The backlog waited about 5–30 seconds to reach a worker, and the last result was durable at about 36 seconds. The local bridge reached eight in-flight requests during bursts. Across the two overlapping trials, database calls including connection setup reported roughly 18–29 ms p95 for admission and 24–30 ms for day reads. The maximum wait for a bridge slot was 15 ms. The injected lost acknowledgments caused a retry of the existing SQL operation, with six total provider dispatches and zero unsettled voice reservations after cleanup. In the abrupt exit case, four reservations remained held until the watchdog closed the original four provider sessions, after which none remained.

The first observed saturation point was the deliberate supervisor admission ceiling. This matrix stopped at the highest agreed local workload. A CPU, memory, PostgreSQL or network saturation point was not reached in the tested profiles.

## Implications for tenfold growth

At 500 authenticated status requests per second, hosted identity checks and REST/pool timing would need their own measurements. At 160 active calls, the single-process admission ceiling, shared voice allowance, and recovery throughput all need review together. Even with sufficient process slots, 160 full voice reservations would request 96,000 seconds from the present 18,000-second pool. A watchdog currently claims one orphan per tick, so crash recovery throughput matters as much as normal admission. Measure shared SQL lock waiting and connection pool usage before sizing additional primaries or changing the reservation scheme. A sustained arrival rate above roughly 12 new journal jobs per minute per primary can build a backlog even when the worker is fast because it attempts one claim every five seconds. The test supports no hosting resize or policy change by itself.

## Running locally

Use Node 22.13 or later and the existing gateway dependency lockfile. The database test additionally needs Python 3.9 or later and a local PostgreSQL 17 distribution with `initdb`, `postgres` and `libpq`. Run from the repository root. On macOS, for each command run inside a loopback-only network sandbox using the wrapper below. On other hosts use equivalent network isolation.

```sh
sandbox-exec -p '(version 1)(allow default)(deny network*)(allow network-inbound (local ip "localhost:*"))(allow network-outbound (remote ip "localhost:*"))' \
  env -i PATH="$PATH" JOURNAL_CAPACITY_SIMULATION=1 \
  node --test server/live-gateway/capacity.simulation.test.mjs
```

```sh
sandbox-exec -p '(version 1)(allow default)(deny network*)(allow network-inbound (local ip "localhost:*"))(allow network-outbound (remote ip "localhost:*"))' \
  env -i PATH="$PATH" python3 supabase/tests/run_capacity_local.py \
  --bin /absolute/path/to/postgresql/bin --libpq /absolute/path/to/postgresql/lib/libpq.dylib
```

The PostgreSQL runner creates and removes its own temporary cluster, binds a private loopback port, applies tracked migrations except the vector-dependent embedding pipeline, and caps the local bridge at eight simultaneous database operations. It uses a server-generated bridge token, empty service environment, synthetic identities and loopback OpenAI HTTP/WebSocket fixtures. Run the two profiles sequentially to avoid competition for the same host CPU. Do not pass hosted configuration.

## Evidence boundaries

The tests exercise the real Node supervisor, Edge handler functions, protected supervisor HTTP listener, WebSocket sideband, existing tool schema and PostgreSQL RPCs. The status profile uses a fixture for authentication and storage. The native database mix uses the real SQL owner checks and roles with synthetic Auth rows and claims. The bridge opens native PostgreSQL connections per RPC, bypassing hosted JWT verification, PostgREST, the managed connection pool and WAN transit. Loopback byte counts cover fixture-side HTTP bodies and WebSocket payloads. They omit HTTP/WebSocket framing, TLS, the Edge-to-primary HTTP leg and direct phone-to-provider audio.

The tests establish bounded throughput on this local setup. They leave hosted limits, production latency, OpenAI service behavior, embedding/HWMT load, WAN/pool behavior, and mixed workloads beyond the measured window unresolved. Existing scoped [voice, date correction and real watchdog acceptance](STAGE_FOUR_COMPLETION_TEST.md) remain applicable. No provider, production or device traffic was used for this investigation.
