"""Dual-mode sandboxed SymPy worker mirroring worker.wl.

Supports one-shot mode (QUOD_SYMPY_REQ / QUOD_SYMPY_RES) and persistent warm daemon mode
(QUOD_SYMPY_DAEMON=1 with line-delimited JSON commands on stdin and QUOD_READY / QUOD_DONE <id> on stdout).
"""
from __future__ import annotations

import json
import os
import signal
import sys
import time
import traceback

# Ensure sibling modules in HOST directory are importable without writing __pycache__
sys.dont_write_bytecode = True
_HOST_DIR = os.path.dirname(os.path.realpath(__file__))
if _HOST_DIR not in sys.path:
    sys.path.insert(0, _HOST_DIR)

import sympy as sp
import wl_to_sympy as wl
import sympy_check


class _RequestTimeout(BaseException):
    """Not an Exception, so that no fallback inside a check takes it for a failed method."""


def _timeout_handler(signum: int, frame: object) -> None:
    raise _RequestTimeout("timed out")


def _versions() -> dict:
    np_ver = ""
    mpl_ver = ""
    try:
        import numpy as np
        np_ver = np.__version__
    except Exception:
        pass
    try:
        import matplotlib
        mpl_ver = matplotlib.__version__
    except Exception:
        pass
    return {
        "sympy": sp.__version__,
        "python": f"{sys.version_info.major}.{sys.version_info.minor}.{sys.version_info.micro}",
        "numpy": np_ver,
        "matplotlib": mpl_ver,
    }


def _handle_request(body: dict, time_limit: int) -> dict:
    mode = body.get("mode", "check")
    start = time.monotonic()
    old_handler = signal.signal(signal.SIGALRM, _timeout_handler)
    signal.setitimer(signal.ITIMER_REAL, max(1.0, float(time_limit)))
    try:
        if mode == "ping":
            info = _versions()
            return {
                "ok": True,
                "text": json.dumps(info),
                "version": info["sympy"],
                "python": info["python"],
                "seconds": round(time.monotonic() - start, 3),
            }
        if mode == "check":
            res = sympy_check.run_check(body, time_limit=time_limit)
            return {
                "ok": True,
                "text": json.dumps(res, separators=(",", ":")),
                "version": sp.__version__,
                "python": f"{sys.version_info.major}.{sys.version_info.minor}.{sys.version_info.micro}",
                "seconds": round(time.monotonic() - start, 3),
            }
        # Matplotlib takes longer to load than all the rest, and a check does without it.
        if mode in ("plot", "plot_pdf"):
            import sympy_plot
        if mode == "plot":
            res = sympy_plot.run_plot(body, fmt="png")
            return {
                "ok": True,
                "text": json.dumps(res, separators=(",", ":")),
                "version": sp.__version__,
                "python": f"{sys.version_info.major}.{sys.version_info.minor}.{sys.version_info.micro}",
                "seconds": round(time.monotonic() - start, 3),
            }
        if mode == "plot_pdf":
            res = sympy_plot.run_plot(body, fmt="pdf")
            return {
                "ok": True,
                "text": json.dumps(res, separators=(",", ":")),
                "version": sp.__version__,
                "python": f"{sys.version_info.major}.{sys.version_info.minor}.{sys.version_info.micro}",
                "seconds": round(time.monotonic() - start, 3),
            }
        return {"ok": False, "error": f"Unknown mode: {mode}"}
    except _RequestTimeout:
        return {"ok": False, "error": f"SymPy ran past {time_limit} seconds and was stopped."}
    except (wl.WLBlockedError, wl.WLParseError) as exc:
        return {"ok": False, "error": str(exc)}
    except Exception as exc:
        msg = f"{type(exc).__name__}: {exc}"
        return {"ok": False, "error": msg[:1000]}
    finally:
        signal.setitimer(signal.ITIMER_REAL, 0.0)
        signal.signal(signal.SIGALRM, old_handler)
        try:
            sp.core.cache.clear_cache()
        except Exception:
            pass
        plt = sys.modules.get("matplotlib.pyplot")
        if plt is not None:
            try:
                plt.close("all")
            except Exception:
                pass


def _execute_file(req_path: str, res_path: str, time_limit: int) -> None:
    try:
        with open(req_path, "r", encoding="utf-8") as fh:
            body = json.load(fh)
        if not isinstance(body, dict):
            answer = {"ok": False, "error": "Request JSON must be an object."}
        else:
            answer = _handle_request(body, time_limit)
    except Exception as exc:
        answer = {"ok": False, "error": f"Could not read the request: {exc}"}
    with open(res_path, "w", encoding="utf-8") as fh:
        json.dump(answer, fh, separators=(",", ":"))


def _daemon_loop(default_limit: int) -> None:
    sys.stdout.write("QUOD_READY\n")
    sys.stdout.flush()
    for line in sys.stdin:
        text = line.strip()
        if not text:
            continue
        if text == "QUIT":
            break
        try:
            msg = json.loads(text)
        except Exception:
            sys.stdout.write("QUOD_DONE 0\n")
            sys.stdout.flush()
            continue
        req_id = str(msg.get("id", "0"))
        req_file = msg.get("req", "")
        res_file = msg.get("res", "")
        req_limit = msg.get("timeLimit", default_limit)
        try:
            req_limit = int(req_limit)
            if req_limit <= 0:
                req_limit = default_limit
        except Exception:
            req_limit = default_limit
        if req_file and res_file:
            try:
                _execute_file(req_file, res_file, req_limit)
            except Exception:
                traceback.print_exc(file=sys.stderr)
        sys.stdout.write(f"QUOD_DONE {req_id}\n")
        sys.stdout.flush()


def main() -> None:
    daemon = os.environ.get("QUOD_SYMPY_DAEMON") == "1"
    req_path = os.environ.get("QUOD_SYMPY_REQ", "")
    res_path = os.environ.get("QUOD_SYMPY_RES", "")
    try:
        time_limit = int(os.environ.get("QUOD_SYMPY_TIME_LIMIT", "90"))
        if time_limit <= 0:
            time_limit = 90
    except Exception:
        time_limit = 90

    if daemon:
        _daemon_loop(time_limit)
    else:
        if not req_path or not res_path:
            sys.stderr.write("QUOD_SYMPY_REQ and QUOD_SYMPY_RES must be set.\n")
            sys.exit(1)
        _execute_file(req_path, res_path, time_limit)


if __name__ == "__main__":
    main()
