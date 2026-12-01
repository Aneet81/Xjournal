"""Run against a disposable empty PostgreSQL database using PG* connection settings."""
import concurrent.futures
import json
import os
from pathlib import Path
import subprocess
from threading import Barrier

ROOT = Path(__file__).resolve().parents[1]
A = "00000000-0000-0000-0000-000000000001"
B = "00000000-0000-0000-0000-000000000002"
C = "00000000-0000-0000-0000-000000000003"
SOURCE = "00000000-0000-0000-0000-000000000004"


def sql(query, role=None, check=True):
    if role:
        query = f"set role {role};\n" + query
    result = subprocess.run(["psql", "-XqAt", "-v", "ON_ERROR_STOP=1"], input=query,
                            text=True, capture_output=True, check=check)
    return result.stdout.strip() if check else result.returncode


def argument(value):
    return "'" + value + "'"


def reserve(owner, talk=None):
    arguments = argument(owner) + (", " + argument(talk) if talk else "")
    return json.loads(sql(f"begin; select public.reserve_talk_voice({arguments}); "
                          "select pg_sleep(0.15); commit;", "service_role"))


def claim():
    return json.loads(sql(f"begin; select public.reserve_talk_organization('{A}','{SOURCE}',2); "
                          "select pg_sleep(0.15); commit;", "service_role"))


def race(*operations):
    barrier = Barrier(len(operations))

    def run(operation):
        barrier.wait(timeout=5)
        return operation()

    with concurrent.futures.ThreadPoolExecutor(max_workers=len(operations)) as workers:
        return list(workers.map(run, operations))


def main():
    socket = Path(os.environ.get("PGHOST", "")).resolve()
    if socket.parent != Path("/private/tmp") or not socket.name.startswith("xjournal-talk-beta-db-"):
        raise SystemExit("Use a fresh disposable PostgreSQL instance with a private Unix socket.")
    if sql("select inet_server_addr() is null and not exists (select 1 from pg_namespace where nspname='journal_private');") != "t":
        raise SystemExit("Expected the empty disposable PostgreSQL database.")
    sql("""create role anon; create role authenticated; create role service_role;
      create schema auth; create schema journal_private;
      create table auth.users(id uuid primary key);
      create table public.session_conversations(
        user_id uuid not null references auth.users(id), record_key text not null,
        revision bigint not null, primary key(user_id,record_key)
      );""")
    sql((ROOT / "migrations/20261124233416_talk_beta_admissions.sql").read_text())
    sql(f"insert into auth.users values ('{A}'),('{B}'),('{C}');"
        f"insert into public.session_conversations values ('{A}','{SOURCE}',2);")
    assert sql("select global_seconds||':'||owner_seconds from journal_private.talk_voice_limits;") == "18000:600"
    sql("update journal_private.talk_voice_limits set global_seconds=90,owner_seconds=60;")
    assert sql(f"select public.reserve_talk_voice('{A}');", "authenticated", check=False) != 0
    assert sql(f"select public.reserve_talk_organization('{A}','{SOURCE}',2);", "authenticated", check=False) != 0
    owner_claim = f"select public.claim_owner_talk_setup('{A}','{SOURCE}');"
    assert sql(owner_claim, "authenticated", check=False) != 0
    assert sorted(race(lambda: sql(owner_claim, "service_role"),
                       lambda: sql(owner_claim, "service_role"))) == ["f", "t"]
    first, second = race(lambda: reserve(A, SOURCE), lambda: reserve(A, SOURCE))
    assert sorted([first["status"], second["status"]]) == ["denied", "reserved"]
    voice = first if first["status"] == "reserved" else second
    assert voice["seconds"] == 60
    winners = race(lambda: reserve(B), lambda: reserve(C))
    assert sorted(row["status"] for row in winners) == ["denied", "reserved"]
    assert next(row["seconds"] for row in winners if row["status"] == "reserved") == 30
    reservation = voice["id"]
    assert sql(f"select public.settle_talk_voice('{reservation}',61);", "service_role") == "f"
    assert reserve(A)["status"] == "denied"
    assert sql(f"select public.settle_talk_voice('{reservation}',20);", "service_role") == "t"
    assert sql(f"select public.settle_talk_voice('{reservation}',20);", "service_role") == "t"
    assert reserve(A, SOURCE)["status"] == "denied"
    assert reserve(A)["seconds"] == 40
    sql("update journal_private.talk_voice_reservations set budget_day=budget_day-1;")
    assert reserve(C)["status"] == "denied"
    sql("update journal_private.talk_voice_reservations set used_seconds=reserved_seconds where used_seconds is null;")
    assert reserve(A)["seconds"] == 60
    attempts = race(claim, claim)
    assert sorted(row["status"] for row in attempts) == ["pending", "reserved"]
    key = next(row["claim"] for row in attempts if row["status"] == "reserved")
    assert sql(f"select public.complete_talk_organization('{A}','{SOURCE}',2,'{B}','{{}}');", "service_role") == "f"
    assert sql(f"select public.complete_talk_organization('{A}','{SOURCE}',2,'{key}','{{}}');", "service_role") == "t"
    assert claim() == {"status": "complete", "result": {}}
    sql(f"delete from public.session_conversations where user_id='{A}';")
    assert claim() == {"status": "stale"}
    assert sql("select count(*) from journal_private.talk_organization_attempts;") == "0"
    # A relay killed before terminal usage leaves exactly one debit in both views.
    sql("truncate journal_private.talk_voice_reservations;"
        "update journal_private.talk_voice_limits set global_seconds=30,owner_seconds=30;")
    lost = reserve(A)
    assert lost["seconds"] == 30
    assert reserve(A)["status"] == "denied"
    assert reserve(B)["status"] == "denied"
    totals = ("select count(*) || ':' || sum(coalesce(used_seconds,reserved_seconds)) || ':' || "
              f"sum(coalesce(used_seconds,reserved_seconds)) filter (where owner_id='{A}') "
              "from journal_private.talk_voice_reservations;")
    assert sql(totals) == "1:30:30"
    for _ in range(2):
        assert sql(f"select public.settle_talk_voice('{lost['id']}',12);", "service_role") == "t"
    assert sql(totals) == "1:12:12"
    print("PostgreSQL: service-only access, two-connection races, partial reservation, settlement, UTC rollover hold, result reuse, source deletion and one 30-second debit with late reconciliation passed.")


if __name__ == "__main__":
    main()
