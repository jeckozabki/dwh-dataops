"""Command-line interface: ``dwh-etl run | dq | status``.

Exit codes: 0 success, 1 step/runtime failure, 2 data-quality failure,
3 configuration, usage or connection error.
"""

from __future__ import annotations

import argparse
import json
import logging
import sys
from collections.abc import Callable, Mapping, Sequence
from datetime import date
from typing import NoReturn, TextIO

from dwh_etl import __version__
from dwh_etl.config import ConfigError, Settings
from dwh_etl.db import ConnectionFailedError, SqlError, SqlServerWarehouse, Warehouse
from dwh_etl.pipeline import ExitCode, RunResult, run_dq_only, run_pipeline

log = logging.getLogger("dwh_etl")

ConnectFn = Callable[[Settings], Warehouse]


class _Parser(argparse.ArgumentParser):
    """ArgumentParser whose usage errors map to exit code 3 (2 is reserved for DQ failures)."""

    def error(self, message: str) -> NoReturn:
        raise ConfigError(f"{self.prog}: {message}")


def _iso_date(value: str) -> date:
    try:
        return date.fromisoformat(value)
    except ValueError:
        raise argparse.ArgumentTypeError(f"expected a date as YYYY-MM-DD, got {value!r}") from None


def build_parser() -> argparse.ArgumentParser:
    parser = _Parser(prog="dwh-etl", description="Run and inspect DwhDemo ETL batches.")
    parser.add_argument("--version", action="version", version=f"%(prog)s {__version__}")
    parser.add_argument("-v", "--verbose", action="store_true", help="debug logging")
    sub = parser.add_subparsers(dest="command", required=True, parser_class=_Parser)

    def add_window(p: argparse.ArgumentParser) -> None:
        p.add_argument(
            "--from",
            dest="window_from",
            type=_iso_date,
            required=True,
            help="first order date of the window (YYYY-MM-DD)",
        )
        p.add_argument(
            "--to",
            dest="window_to",
            type=_iso_date,
            required=True,
            help="last order date of the window, inclusive (YYYY-MM-DD)",
        )
        p.add_argument("--json", action="store_true", help="print the result as JSON")

    run = sub.add_parser("run", help="run a full ETL batch for an order-date window")
    add_window(run)
    run.add_argument(
        "--effective-date",
        type=_iso_date,
        default=None,
        help="SCD2 effective date for product changes (default: today, UTC)",
    )

    dq = sub.add_parser("dq", help="run only the data-quality checks for a window")
    add_window(dq)

    status = sub.add_parser("status", help="show the most recent batches")
    status.add_argument("--limit", type=int, default=10, help="number of batches (default 10)")
    status.add_argument("--json", action="store_true", help="print the result as JSON")
    return parser


def _print_result(result: RunResult, as_json: bool, out: TextIO) -> None:
    if as_json:
        json.dump(result.to_dict(), out, indent=2)
        out.write("\n")
        return
    out.write(
        f"batch {result.batch_id}  window {result.window_from} .. {result.window_to}  "
        f"status {result.status}  exit {int(result.exit_code)}\n"
    )
    for s in result.steps:
        out.write(
            f"  {s.step_name:<28} {s.status:<10} ins={s.rows_inserted:<7} "
            f"upd={s.rows_updated:<6} del={s.rows_deleted:<7} {s.duration_ms or 0} ms\n"
        )
        if s.error_message:
            out.write(f"      error {s.error_number}: {s.error_message}\n")
    if result.dq is not None:
        failed = [c for c in result.dq.checks if not c.passed]
        out.write(
            f"  data quality: {len(result.dq.checks) - len(failed)}/{len(result.dq.checks)} "
            f"checks passed\n"
        )
        for c in failed:
            extra = (
                f" expected={c.expected_value} actual={c.actual_value}"
                if c.expected_value is not None
                else ""
            )
            out.write(
                f"      FAILED {c.check_name} ({c.severity}) rows={c.failed_row_count}{extra}\n"
            )
    if result.error:
        out.write(f"  error: {result.error}\n")


def _cmd_status(wh: Warehouse, limit: int, as_json: bool, out: TextIO) -> ExitCode:
    batches = wh.recent_batches(limit)
    if as_json:
        json.dump(
            [
                {
                    "batch_id": b.batch_id,
                    "window_from": b.window_from.isoformat(),
                    "window_to": b.window_to.isoformat(),
                    "status": b.status,
                    "started_at_utc": b.started_at_utc.isoformat(),
                    "ended_at_utc": b.ended_at_utc.isoformat() if b.ended_at_utc else None,
                    "steps": b.step_count,
                    "failed_steps": b.failed_steps,
                    "rows_inserted": b.rows_inserted,
                    "error": b.error_message,
                }
                for b in batches
            ],
            out,
            indent=2,
        )
        out.write("\n")
    else:
        for b in batches:
            out.write(
                f"{b.batch_id:>6}  {b.window_from} .. {b.window_to}  {b.status:<10} "
                f"steps={b.step_count} failed={b.failed_steps} rows={b.rows_inserted}"
                f"{'  ' + b.error_message if b.error_message else ''}\n"
            )
    return ExitCode.OK


def main(
    argv: Sequence[str] | None = None,
    env: Mapping[str, str] | None = None,
    connect: ConnectFn = SqlServerWarehouse.connect,
    out: TextIO | None = None,
) -> int:
    out = out or sys.stdout
    try:
        args = build_parser().parse_args(argv)
    except ConfigError as exc:
        sys.stderr.write(f"{exc}\n")
        return ExitCode.CONFIG_ERROR

    logging.basicConfig(
        level=logging.DEBUG if args.verbose else logging.INFO,
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
        stream=sys.stderr,
        force=True,
    )

    try:
        if args.command in ("run", "dq") and args.window_to < args.window_from:
            raise ConfigError("--to must not be earlier than --from")
        settings = Settings.from_env(env)
        log.info("connecting to %s", settings.describe())
        wh = connect(settings)
    except (ConfigError, ConnectionFailedError) as exc:
        log.error("%s", exc)
        return ExitCode.CONFIG_ERROR

    try:
        if args.command == "status":
            return _cmd_status(wh, args.limit, args.json, out)
        if args.command == "run":
            result = run_pipeline(wh, args.window_from, args.window_to, args.effective_date)
        else:
            result = run_dq_only(wh, args.window_from, args.window_to)
        _print_result(result, args.json, out)
        return result.exit_code
    except SqlError as exc:
        log.error("%s", exc)
        return ExitCode.STEP_FAILED
    except Exception:
        log.exception("unexpected error")
        return ExitCode.STEP_FAILED
    finally:
        try:
            wh.close()
        except SqlError as exc:
            log.warning("error closing connection: %s", exc)


if __name__ == "__main__":  # pragma: no cover
    sys.exit(main())
