"""SymPy-based mathematical verification engine mirroring check.wl's JSON contract."""
from __future__ import annotations

import cmath
import math
import random
import re
import signal
import time
from typing import Any, Dict, List, Optional, Sequence, Set, Tuple

import mpmath
import sympy as sp

import wl_to_sympy as wl


class _StepTimeout(TimeoutError):
    pass


def _alarm_handler(signum: int, frame: Any) -> None:
    raise _StepTimeout("timed out")


def _with_timeout(seconds: float, fn: Any, default: Any = None) -> Any:
    if seconds <= 0:
        return default
    old = signal.signal(signal.SIGALRM, _alarm_handler)
    signal.setitimer(signal.ITIMER_REAL, max(0.05, seconds))
    try:
        return fn()
    except _StepTimeout:
        return default
    finally:
        signal.setitimer(signal.ITIMER_REAL, 0.0)
        signal.signal(signal.SIGALRM, old)


def _is_plain_symbol(expr: Any) -> bool:
    return isinstance(expr, sp.Symbol)


def _is_domain_symbol(sym: sp.Symbol) -> bool:
    return sym.name in wl.DOMAIN_NAMES


def _free_vars(exprs: Sequence[Any]) -> List[sp.Symbol]:
    seen: Dict[str, sp.Symbol] = {}
    for e in exprs:
        if hasattr(e, "free_symbols"):
            for s in sorted(e.free_symbols, key=lambda x: x.name):
                if isinstance(s, sp.Symbol) and not _is_domain_symbol(s) and s.name not in seen:
                    seen[s.name] = s
    return list(seen.values())


def _is_unknown_applied_func(node: Any) -> bool:
    return (
        isinstance(node, sp.core.function.AppliedUndef)
        and not node.func.__name__.startswith("__rsub_")
    )


def _extract_symbol_assumptions(assum_asts: Sequence[Any], ctx: wl.WLContext) -> Dict[str, Dict[str, Any]]:
    """Extract SymPy Symbol keyword assumptions from WL domain predicates."""
    out: Dict[str, Dict[str, Any]] = {}

    def mark(sym_name: str, **kw: Any) -> None:
        d = out.setdefault(sym_name, {})
        d.update(kw)

    def sym_key(ast: Any) -> Optional[str]:
        norm = ctx.normalize_subscript_key(ast)
        if isinstance(norm, wl.Sym) and norm.name not in wl.DOMAIN_NAMES:
            return norm.name
        return None

    domain_map = {
        "Reals": {"real": True},
        "Integers": {"integer": True},
        "Rationals": {"rational": True},
        "Complexes": {"complex": True},
        "PositiveReals": {"positive": True},
        "NegativeReals": {"negative": True},
        "NonNegativeReals": {"nonnegative": True},
        "NonPositiveReals": {"nonpositive": True},
        "PositiveIntegers": {"integer": True, "positive": True},
        "NegativeIntegers": {"integer": True, "negative": True},
        "NonNegativeIntegers": {"integer": True, "nonnegative": True},
        "NonPositiveIntegers": {"integer": True, "nonpositive": True},
    }

    def visit(ast: Any) -> None:
        if not isinstance(ast, wl.Call) or not isinstance(ast.head, wl.Sym):
            return
        h = ast.head.name
        if h == "And":
            for a in ast.args:
                visit(a)
            return
        if h == "Element" and len(ast.args) == 2 and isinstance(ast.args[1], wl.Sym):
            kw = domain_map.get(ast.args[1].name)
            if kw:
                if isinstance(ast.args[0], wl.Lst):
                    for item in ast.args[0].items:
                        k = sym_key(item)
                        if k:
                            mark(k, **kw)
                else:
                    k = sym_key(ast.args[0])
                    if k:
                        mark(k, **kw)
            return
        if len(ast.args) == 2:
            a, b = ast.args
            is_zero_b = isinstance(b, wl.Num) and b.raw in ("0", "0.0")
            is_zero_a = isinstance(a, wl.Num) and a.raw in ("0", "0.0")
            if h == "Greater" and is_zero_b and (k := sym_key(a)):
                mark(k, positive=True)
            elif h == "GreaterEqual" and is_zero_b and (k := sym_key(a)):
                mark(k, nonnegative=True)
            elif h == "Less" and is_zero_b and (k := sym_key(a)):
                mark(k, negative=True)
            elif h == "LessEqual" and is_zero_b and (k := sym_key(a)):
                mark(k, nonpositive=True)
            elif h == "Less" and is_zero_a and (k := sym_key(b)):
                mark(k, positive=True)
            elif h == "LessEqual" and is_zero_a and (k := sym_key(b)):
                mark(k, nonnegative=True)
            elif h == "Greater" and is_zero_a and (k := sym_key(b)):
                mark(k, negative=True)
            elif h == "GreaterEqual" and is_zero_a and (k := sym_key(b)):
                mark(k, nonpositive=True)
            elif h == "Unequal" and is_zero_b and (k := sym_key(a)):
                mark(k, nonzero=True)
            elif h == "Unequal" and is_zero_a and (k := sym_key(b)):
                mark(k, nonzero=True)

    for a in assum_asts:
        visit(a)
    return out


def _flatten_and(expr: Any) -> List[Any]:
    if isinstance(expr, sp.And):
        out: List[Any] = []
        for a in expr.args:
            out.extend(_flatten_and(a))
        return out
    if expr is sp.true or expr is True:
        return []
    return [expr]


def _check_inequality_cycle(parts: Sequence[Any]) -> bool:
    """Detect strict contradiction cycles in >, >=, <, <=, == over symbols & unknown function calls."""
    # Map each distinct unknown AppliedUndef or expr to a canonical node key
    edges: Dict[str, List[Tuple[str, bool]]] = {}  # u -> [(v, strict)] meaning u > v or u >= v
    equalities: List[Tuple[str, str]] = []

    def add_edge(u: str, v: str, strict: bool) -> None:
        edges.setdefault(u, []).append((v, strict))

    for p in parts:
        if isinstance(p, sp.StrictGreaterThan):
            add_edge(str(p.lhs), str(p.rhs), True)
        elif isinstance(p, sp.GreaterThan):
            add_edge(str(p.lhs), str(p.rhs), False)
        elif isinstance(p, sp.StrictLessThan):
            add_edge(str(p.rhs), str(p.lhs), True)
        elif isinstance(p, sp.LessThan):
            add_edge(str(p.rhs), str(p.lhs), False)
        elif isinstance(p, sp.Equality):
            add_edge(str(p.lhs), str(p.rhs), False)
            add_edge(str(p.rhs), str(p.lhs), False)
            equalities.append((str(p.lhs), str(p.rhs)))

    nodes = list(edges.keys())
    if not nodes:
        return False
    # Check if any node can reach itself with at least one strict edge
    for start in nodes:
        # State: (node, seen_strict)
        stack = [(start, False)]
        visited: Set[Tuple[str, bool]] = set()
        while stack:
            cur, has_strict = stack.pop()
            for nxt, strict in edges.get(cur, []):
                new_strict = has_strict or strict
                if nxt == start and new_strict:
                    return True
                state = (nxt, new_strict)
                if state not in visited:
                    visited.add(state)
                    stack.append(state)
    return False


def _eval_numeric(expr: Any, subs: Dict[sp.Symbol, Any], dps: int = 35) -> Any:
    """Evaluate SymPy expression at `subs` using mpmath for high precision & inert integrals/sums."""
    if isinstance(expr, (list, tuple)):
        return [_eval_numeric(e, subs, dps=dps) for e in expr]
    if isinstance(expr, sp.MatrixBase):
        return [[_eval_numeric(expr[r, c], subs, dps=dps) for c in range(expr.cols)] for r in range(expr.rows)]

    subbed = expr.subs(subs) if hasattr(expr, "subs") else expr
    with mpmath.workdps(dps):
        try:
            return _mp_eval(subbed)
        except Exception:
            try:
                val = complex(subbed.evalf(dps))
                if abs(val.imag) <= 1e-18 * (abs(val.real) + 1.0):
                    return mpmath.mpf(val.real)
                return mpmath.mpc(val.real, val.imag)
            except Exception:
                return None


def _mp_eval(expr: Any) -> Any:
    if expr is sp.oo or expr is sp.zoo or expr is -sp.oo or expr is sp.nan:
        return None
    if isinstance(expr, (int, float)):
        return mpmath.mpf(expr)
    if isinstance(expr, complex):
        return mpmath.mpc(expr.real, expr.imag)
    if isinstance(expr, sp.Integral):
        fn_expr = expr.function
        limits = expr.limits
        if len(limits) == 1 and len(limits[0]) == 3:
            var, a, b = limits[0]
            a_val = _mp_limit(a)
            b_val = _mp_limit(b)
            if a_val is None or b_val is None:
                return None
            def f(t: Any) -> Any:
                v = _mp_eval(fn_expr.subs(var, sp.Float(str(mpmath.re(t)), 35) if isinstance(t, mpmath.mpf) else t))
                if v is None:
                    raise ValueError("non-finite integrand")
                return v
            # Faster lambdify when possible
            try:
                fast = sp.lambdify(var, fn_expr, modules=["mpmath"])
                res = mpmath.quad(fast, [a_val, b_val])
            except Exception:
                res = mpmath.quad(f, [a_val, b_val])
            return _clean_mp(res)
        if len(limits) == 2 and all(len(l) == 3 for l in limits):
            (v1, a1, b1), (v2, a2, b2) = limits
            fast = sp.lambdify((v1, v2), fn_expr, modules=["mpmath"])
            res = mpmath.quad(fast, [_mp_limit(a1), _mp_limit(b1)], [_mp_limit(a2), _mp_limit(b2)])
            return _clean_mp(res)
        return None
    if isinstance(expr, sp.Sum):
        fn_expr = expr.function
        limits = expr.limits
        if len(limits) == 1 and len(limits[0]) == 3:
            var, a, b = limits[0]
            if a.is_number and b.is_number and b != sp.oo and a != -sp.oo:
                lo, hi = int(round(float(a.evalf()))), int(round(float(b.evalf())))
                if hi - lo <= 5000:
                    total = mpmath.mpc(0)
                    for k in range(lo, hi + 1):
                        val = _mp_eval(fn_expr.subs(var, k))
                        if val is None:
                            return None
                        total += val
                    return _clean_mp(total)
            fast = sp.lambdify(var, fn_expr, modules=["mpmath"])
            res = mpmath.nsum(fast, [_mp_limit(a), _mp_limit(b)])
            return _clean_mp(res)
        return None
    if isinstance(expr, sp.Product):
        fn_expr = expr.function
        limits = expr.limits
        if len(limits) == 1 and len(limits[0]) == 3:
            var, a, b = limits[0]
            if a.is_number and b.is_number and b != sp.oo and a != -sp.oo:
                lo, hi = int(round(float(a.evalf()))), int(round(float(b.evalf())))
                if hi - lo <= 2000:
                    total = mpmath.mpc(1)
                    for k in range(lo, hi + 1):
                        val = _mp_eval(fn_expr.subs(var, k))
                        if val is None:
                            return None
                        total *= val
                    return _clean_mp(total)
        return None
    if hasattr(expr, "evalf"):
        # Replace remaining nested Integrals/Sums/Products recursively
        replacements = {}
        for sub in expr.atoms(sp.Integral, sp.Sum, sp.Product):
            val = _mp_eval(sub)
            if val is None:
                return None
            if isinstance(val, mpmath.mpf):
                replacements[sub] = sp.Float(mpmath.nstr(val, 35), 35)
            else:
                replacements[sub] = sp.Float(mpmath.nstr(mpmath.re(val), 35), 35) + sp.I * sp.Float(mpmath.nstr(mpmath.im(val), 35), 35)
        if replacements:
            expr = expr.subs(replacements)
        val = expr.evalf(35)
        if val.has(sp.oo, sp.zoo, sp.nan, -sp.oo):
            return None
        re_v, im_v = val.as_real_imag()
        re_s = str(re_v.evalf(35))
        im_s = str(im_v.evalf(35))
        re_m = mpmath.mpf(re_s)
        im_m = mpmath.mpf(im_s)
        if abs(im_m) <= mpmath.mpf("1e-22") * (abs(re_m) + 1):
            return re_m
        return mpmath.mpc(re_m, im_m)
    return None


def _mp_limit(x: Any) -> Any:
    if x is sp.oo:
        return mpmath.inf
    if x is -sp.oo:
        return -mpmath.inf
    v = _mp_eval(x)
    return v


def _clean_mp(val: Any) -> Any:
    if not mpmath.isfinite(val):
        return None
    if isinstance(val, mpmath.mpc) and abs(val.imag) <= mpmath.mpf("1e-22") * (abs(val.real) + 1):
        return val.real
    return val


def _format_mp(val: Any) -> str:
    if isinstance(val, list):
        return "[" + ", ".join(_format_mp(v) for v in val) + "]"
    if isinstance(val, mpmath.mpf):
        return mpmath.nstr(val, 6)
    if isinstance(val, mpmath.mpc):
        r, im = mpmath.re(val), mpmath.im(val)
        if abs(im) < mpmath.mpf("1e-12") * (abs(r) + 1):
            return mpmath.nstr(r, 6)
        sign = "+" if im >= 0 else "-"
        return f"{mpmath.nstr(r, 6)} {sign} {mpmath.nstr(abs(im), 6)}*I"
    return str(val)


def _eval_pred(pred: Any, point: Dict[sp.Symbol, Any]) -> Optional[bool]:
    if pred is sp.true or pred is True:
        return True
    if pred is sp.false or pred is False:
        return False
    if isinstance(pred, sp.Function) and pred.func.__name__ == "Element":
        x, dom = pred.args
        xv = _eval_numeric(x, point)
        if xv is None:
            return None
        dname = str(dom)
        is_real = isinstance(xv, mpmath.mpf) or abs(mpmath.im(xv)) <= mpmath.mpf("1e-15") * (abs(mpmath.re(xv)) + 1)
        xr = mpmath.re(xv)
        if dname == "Reals":
            return is_real
        if dname == "PositiveReals":
            return is_real and xr > 0
        if dname == "NegativeReals":
            return is_real and xr < 0
        if dname == "NonNegativeReals":
            return is_real and xr >= 0
        if dname == "NonPositiveReals":
            return is_real and xr <= 0
        if dname == "Integers":
            return is_real and abs(xr - mpmath.nint(xr)) < mpmath.mpf("1e-12")
        if dname == "PositiveIntegers":
            return is_real and xr > 0 and abs(xr - mpmath.nint(xr)) < mpmath.mpf("1e-12")
        if dname == "Complexes":
            return True
        return None
    if isinstance(pred, (sp.StrictGreaterThan, sp.GreaterThan, sp.StrictLessThan, sp.LessThan)):
        lv = _eval_numeric(pred.lhs, point)
        rv = _eval_numeric(pred.rhs, point)
        if lv is None or rv is None:
            return None
        if isinstance(lv, mpmath.mpc) or isinstance(rv, mpmath.mpc):
            return None
        if isinstance(pred, sp.StrictGreaterThan):
            return bool(lv > rv)
        if isinstance(pred, sp.GreaterThan):
            return bool(lv >= rv)
        if isinstance(pred, sp.StrictLessThan):
            return bool(lv < rv)
        return bool(lv <= rv)
    if isinstance(pred, sp.Equality):
        lv = _eval_numeric(pred.lhs, point)
        rv = _eval_numeric(pred.rhs, point)
        if lv is None or rv is None:
            return None
        return bool(abs(lv - rv) <= mpmath.mpf("1e-9") * (abs(lv) + abs(rv) + 1))
    if isinstance(pred, sp.Unequality):
        lv = _eval_numeric(pred.lhs, point)
        rv = _eval_numeric(pred.rhs, point)
        if lv is None or rv is None:
            return None
        return bool(abs(lv - rv) > mpmath.mpf("1e-9") * (abs(lv) + abs(rv) + 1))
    if isinstance(pred, sp.And):
        vals = [_eval_pred(a, point) for a in pred.args]
        if any(v is False for v in vals):
            return False
        return True if all(v is True for v in vals) else None
    if isinstance(pred, sp.Or):
        vals = [_eval_pred(a, point) for a in pred.args]
        if any(v is True for v in vals):
            return True
        return False if all(v is False for v in vals) else None
    if isinstance(pred, sp.Not):
        v = _eval_pred(pred.args[0], point)
        return None if v is None else (not v)
    return None


def _check_assumptions_consistency(
    parts: Sequence[Any],
    rng: random.Random,
    assump_map: Dict[str, Dict[str, Any]],
) -> Tuple[str, List[Any]]:
    """Return (state, trusted_parts) where state is 'fine', 'clash', or 'unknown'."""
    if not parts:
        return "fine", []
    # Check direct boolean contradictions
    for p in parts:
        if p is sp.false or p is False:
            return "clash", []
    # Check inequality/equality cycle contradictions across symbols & unknown functions
    if _check_inequality_cycle(parts):
        return "clash", []
    # Check per-symbol direct contradictions (e.g. x > 0 && x < 0, x == 0 && x != 0)
    bounds: Dict[str, List[Tuple[str, Any]]] = {}
    for p in parts:
        if isinstance(p, (sp.StrictGreaterThan, sp.GreaterThan, sp.StrictLessThan, sp.LessThan, sp.Equality, sp.Unequality)):
            if isinstance(p.lhs, sp.Symbol) and p.rhs.is_number:
                bounds.setdefault(p.lhs.name, []).append((type(p).__name__, p.rhs))
            elif isinstance(p.rhs, sp.Symbol) and p.lhs.is_number:
                flip = {
                    "StrictGreaterThan": "StrictLessThan",
                    "GreaterThan": "LessThan",
                    "StrictLessThan": "StrictGreaterThan",
                    "LessThan": "GreaterThan",
                    "Equality": "Equality",
                    "Unequality": "Unequality",
                }
                bounds.setdefault(p.rhs.name, []).append((flip[type(p).__name__], p.lhs))
    for sname, items in bounds.items():
        lo: Optional[Tuple[Any, bool]] = None  # (val, strict)
        hi: Optional[Tuple[Any, bool]] = None
        eqs: List[Any] = []
        nes: List[Any] = []
        for op, val in items:
            try:
                fv = float(val.evalf())
            except Exception:
                continue
            if op == "StrictGreaterThan":
                if lo is None or fv > lo[0] or (fv == lo[0] and not lo[1]):
                    lo = (fv, True)
            elif op == "GreaterThan":
                if lo is None or fv > lo[0]:
                    lo = (fv, False)
            elif op == "StrictLessThan":
                if hi is None or fv < hi[0] or (fv == hi[0] and not hi[1]):
                    hi = (fv, True)
            elif op == "LessThan":
                if hi is None or fv < hi[0]:
                    hi = (fv, False)
            elif op == "Equality":
                eqs.append(fv)
            elif op == "Unequality":
                nes.append(fv)
        if lo is not None and hi is not None:
            if lo[0] > hi[0] or (lo[0] == hi[0] and (lo[1] or hi[1])):
                return "clash", []
        for ev in eqs:
            if lo is not None and (ev < lo[0] or (lo[1] and ev == lo[0])):
                return "clash", []
            if hi is not None and (ev > hi[0] or (hi[1] and ev == hi[0])):
                return "clash", []
            if any(abs(ev - nv) == 0 for nv in nes):
                return "clash", []
            if len(eqs) > 1 and any(abs(ev - e2) > 0 for e2 in eqs):
                return "clash", []

    # Check if there are any unknown function applications or special functions in assumptions
    has_unknown_funcs = any(bool(p.atoms(sp.core.function.AppliedUndef)) for p in parts if hasattr(p, "atoms"))
    has_transcendental = any(
        bool(p.atoms(sp.besselj, sp.bessely, sp.besseli, sp.besselk, sp.gamma, sp.erf, sp.sin, sp.cos))
        for p in parts
        if hasattr(p, "atoms")
    )
    if not has_unknown_funcs and not has_transcendental:
        # Check satisfiability quickly with random sampling if needed
        vars_list = _free_vars(parts)
        if not vars_list:
            return "fine", list(parts)
        for _ in range(40):
            pt = _draw_point(vars_list, assump_map, rng)
            verdicts = [_eval_pred(p, pt) for p in parts]
            if all(v is True for v in verdicts):
                return "fine", list(parts)
        # If no direct contradiction was found for simple algebraic constraints, still treat as fine
        return "fine", list(parts)

    # For unknown functions / transcendentals, witness satisfiability by random draws
    vars_list = _free_vars(parts)
    for _ in range(60):
        pt = _draw_point(vars_list, assump_map, rng)
        if all(_eval_pred(p, pt) is True for p in parts):
            return "fine", list(parts)

    # Collect individually satisfiable parts as trusted
    trusted: List[Any] = []
    for p in parts:
        if isinstance(p, sp.Function) and p.func.__name__ == "Element":
            trusted.append(p)
        elif not p.atoms(sp.core.function.AppliedUndef, sp.besselj, sp.bessely, sp.besseli, sp.besselk):
            trusted.append(p)
    return "unknown", trusted


def _draw_point(
    vars_list: Sequence[sp.Symbol],
    assump_map: Dict[str, Dict[str, Any]],
    rng: random.Random,
    flipped: Set[sp.Symbol] = frozenset(),
    turned: Set[sp.Symbol] = frozenset(),
) -> Dict[sp.Symbol, Any]:
    point: Dict[sp.Symbol, Any] = {}
    for v in vars_list:
        props = assump_map.get(v.name, {})
        if props.get("integer"):
            val = rng.randint(1, 7)
            if v in flipped or props.get("negative"):
                val = -val
            point[v] = sp.Integer(val)
            continue
        bucket = rng.choices([(0.35, 4.65), (0.02, 0.98), (4.0, 20.0)], weights=[2, 1, 1])[0]
        mag = rng.uniform(bucket[0], bucket[1])
        if v in turned:
            ang = rng.uniform(-math.pi, math.pi)
            point[v] = sp.Float(mag * math.cos(ang), 20) + sp.I * sp.Float(mag * math.sin(ang), 20)
        elif v in flipped or props.get("negative"):
            point[v] = sp.Float(-mag, 20)
        else:
            point[v] = sp.Float(mag, 20)
    return point


def _simplify_zero(diff: Any, timeout_s: float = 5.0) -> Any:
    """Attempt to prove `diff == 0` symbolically."""
    def work() -> Any:
        if isinstance(diff, sp.MatrixBase):
            simplified = diff.applyfunc(sp.simplify)
            if all(e == 0 for e in simplified):
                return True
            if all(e.is_number for e in simplified) and any(e != 0 for e in simplified):
                return False
            return None
        if isinstance(diff, (list, tuple)):
            results = [_simplify_zero(d, timeout_s=max(0.5, timeout_s / max(len(diff), 1))) for d in diff]
            if all(r is True for r in results):
                return True
            if any(r is False for r in results):
                return False
            return None
        if diff == 0:
            return True
        if diff.is_number and diff != 0:
            # Verify numerically before claiming False
            ev = _mp_eval(diff)
            if ev is not None and abs(ev) > mpmath.mpf("1e-20"):
                return False
        for fn in (
            lambda e: sp.expand(e),
            lambda e: sp.cancel(e),
            lambda e: sp.simplify(e),
            lambda e: sp.trigsimp(e),
            lambda e: sp.powsimp(e, combine="all"),
        ):
            try:
                res = fn(diff)
                if res == 0:
                    return True
                if isinstance(res, sp.Piecewise):
                    # Extract condition where Piecewise equals 0
                    for val, cond in res.args:
                        if val == 0 and cond is not True and cond is not sp.true:
                            return cond
            except Exception:
                continue
        return None

    return _with_timeout(timeout_s, work, default=None)


def _symbol_assumptions_clash(assump_map: Dict[str, Dict[str, Any]]) -> bool:
    for _, props in assump_map.items():
        if props.get("positive") and (props.get("negative") or props.get("nonpositive")):
            return True
        if props.get("negative") and (props.get("positive") or props.get("nonnegative")):
            return True
        if props.get("positive") and props.get("zero"):
            return True
        if props.get("negative") and props.get("zero"):
            return True
        if props.get("nonzero") and props.get("zero"):
            return True
        if props.get("nonnegative") and props.get("nonpositive"):
            # Together they force zero; clash only if nonzero is also set
            if props.get("nonzero"):
                return True
        # Validate directly via SymPy safely
        try:
            if props:
                sp.Symbol("_test", **props)
        except Exception:
            return True
    return False


def _compare_numeric(lv: Any, rv: Any, tolerance: Optional[float] = None) -> Optional[bool]:
    if lv is None or rv is None:
        return None
    if isinstance(lv, list) and isinstance(rv, list):
        if len(lv) != len(rv):
            return False
        parts = [_compare_numeric(a, b, tolerance=tolerance) for a, b in zip(lv, rv)]
        if any(p is False for p in parts):
            return False
        return True if all(p is True for p in parts) else None
    if isinstance(lv, list) or isinstance(rv, list):
        return False
    try:
        err = abs(lv - rv)
        size = max(abs(lv), abs(rv))
        if not mpmath.isfinite(err) or not mpmath.isfinite(size):
            return None
        if tolerance is not None:
            return bool(err <= mpmath.mpf(str(tolerance)) * size)
        if size == 0:
            return bool(err == 0)
        if err <= mpmath.mpf("1e-9") * size:
            return True
        if err > mpmath.mpf("1e-9") * size:
            return False
        return None
    except Exception:
        return None


def _diagnose_counterexample(
    lhs: Any,
    rhs: Any,
    bad_lv: Any,
    bad_rv: Any,
    own: Sequence[sp.Symbol],
    vars_list: Sequence[sp.Symbol],
    assump_map: Dict[str, Dict[str, Any]],
    assum_parts: Sequence[Any],
    rng: random.Random,
    ctx: wl.WLContext,
) -> Dict[str, str]:
    """Identify sign flip, constant factor, or constant offset on scalar counterexamples."""
    if isinstance(lhs, (list, sp.MatrixBase)) or isinstance(rhs, (list, sp.MatrixBase)):
        return {}
    if lhs.atoms(sp.Integral, sp.Sum, sp.Product) or rhs.atoms(sp.Integral, sp.Sum, sp.Product):
        return {}

    def work() -> Dict[str, str]:
        own_set = set(own)
        # 1. Symbolic ratio
        try:
            ratio = sp.simplify(lhs / rhs)
            if ratio != 0 and ratio != 1 and not (ratio.free_symbols & own_set) and ratio.is_number:
                return {
                    "relation": "ratio",
                    "factor": ctx.format_display(ratio),
                    "factorTeX": ctx.format_latex(ratio),
                }
        except Exception:
            pass
        # 2. Symbolic offset
        try:
            delta = sp.simplify(lhs - rhs)
            if delta != 0 and not (delta.free_symbols & own_set) and delta.is_number:
                return {
                    "relation": "offset",
                    "offset": ctx.format_display(delta),
                    "offsetTeX": ctx.format_latex(delta),
                }
        except Exception:
            pass
        # 3. Numeric fallback ratio against common constants confirmed at 2 additional points
        if bad_lv is not None and bad_rv is not None and bad_lv != 0 and bad_rv != 0:
            try:
                r0 = bad_lv / bad_rv
            except Exception:
                return {}
            candidates = [
                sp.Integer(-1), sp.Integer(2), sp.Integer(-2),
                sp.Rational(1, 2), sp.Rational(-1, 2),
                sp.Integer(4), sp.Rational(1, 4),
                sp.pi, -sp.pi, 1 / sp.pi, 2 * sp.pi, -2 * sp.pi, 1 / (2 * sp.pi),
                sp.I, -sp.I,
            ]
            hit = None
            for cand in candidates:
                cm = _mp_eval(cand)
                if cm is not None and abs(r0 - cm) <= mpmath.mpf("1e-7") * max(mpmath.mpf(1), abs(cm)):
                    hit = (cand, cm)
                    break
            if hit is not None:
                cand, cm = hit
                extra = 0
                tries = 0
                ok = True
                while extra < 2 and tries < 20 and ok:
                    tries += 1
                    pt = _draw_point(vars_list, assump_map, rng)
                    if all(_eval_pred(p, pt) is not False for p in assum_parts):
                        lv = _eval_numeric(lhs, pt)
                        rv = _eval_numeric(rhs, pt)
                        if lv is not None and rv is not None and rv != 0:
                            if abs(lv / rv - cm) <= mpmath.mpf("1e-6") * max(mpmath.mpf(1), abs(cm)):
                                extra += 1
                            else:
                                ok = False
                if ok and extra >= 2:
                    return {
                        "relation": "ratio",
                        "factor": ctx.format_display(cand),
                        "factorTeX": ctx.format_latex(cand),
                    }
        return {}

    return _with_timeout(2.0, work, default={}) or {}


def _check_equations_non_vanishing(
    name: sp.Symbol,
    eqs: Sequence[sp.Equality],
    solved_expr: sp.Expr,
    aux_vars: Sequence[sp.Symbol],
    assum_parts: Sequence[Any],
    assump_map: Dict[str, Dict[str, Any]],
) -> Optional[sp.Symbol]:
    """Return a symbol whose non-vanishing is required for the solved expression to be uniquely fixed, if not assumed."""
    if not eqs:
        return None
    # Collect multiplicative factors of the coefficient of `name` after eliminating auxiliary unknowns
    try:
        # Express linear/polynomial system in unknowns [name, *aux_vars]
        target_vars = [name] + list(aux_vars)
        diffs = [eq.lhs - eq.rhs for eq in eqs]
        # Only inspect if system is linear in target_vars
        A, b = sp.linear_eq_to_matrix(diffs, target_vars)
        det = sp.factor(A.det())
        # Look for simple free-symbol factors in det that are NOT guaranteed nonzero by assumptions
        factors = det.as_ordered_factors() if isinstance(det, sp.Mul) else [det]
        for fac in factors:
            base = fac.base if isinstance(fac, sp.Pow) else fac
            if isinstance(base, sp.Symbol) and base not in target_vars:
                props = assump_map.get(base.name, {})
                if props.get("positive") or props.get("negative") or props.get("nonzero"):
                    continue
                if any(isinstance(p, sp.Unequality) and ((p.lhs == base and p.rhs == 0) or (p.rhs == base and p.lhs == 0)) for p in assum_parts):
                    continue
                # Check if setting base = 0 actually leaves `name` undetermined
                zero_diffs = [d.subs(base, 0) for d in diffs]
                A0, b0 = sp.linear_eq_to_matrix(zero_diffs, target_vars)
                if A0.det() == 0 and b0.subs(name, 0) == sp.zeros(*b0.shape):
                    return base
    except Exception:
        pass
    return None


def _run_single_pass(
    defs_code: Sequence[str],
    assums_code: Sequence[str],
    steps_in: Sequence[Dict[str, Any]],
    deadline: float,
) -> List[Dict[str, Any]]:
    ctx = wl.WLContext()
    rng = random.Random(1)

    # Parse all ASTs first so running subscripts can be detected globally
    def_asts = []
    for code in defs_code:
        r = wl.parse_rule_ast(code)
        if r is not None:
            def_asts.append(r)
    assum_asts = [wl.parse_wl(c) for c in assums_code]
    step_asts: List[Dict[str, Any]] = []
    all_raw_asts: List[Any] = [r.lhs for r in def_asts] + [r.rhs for r in def_asts] + list(assum_asts)
    for st in steps_in:
        entry: Dict[str, Any] = {"tolerance": st.get("tolerance")}
        if st.get("equations"):
            entry["equations"] = [wl.parse_wl(e) for e in st["equations"]]
            all_raw_asts.extend(entry["equations"])
        if st.get("claim"):
            entry["claim"] = wl.parse_wl(st["claim"])
            all_raw_asts.append(entry["claim"])
        if st.get("left"):
            entry["left"] = wl.parse_wl(st["left"])
            all_raw_asts.append(entry["left"])
        if st.get("right"):
            entry["right"] = wl.parse_wl(st["right"])
            all_raw_asts.append(entry["right"])
        step_asts.append(entry)

    ctx.register_running_subscripts(all_raw_asts)

    # Normalize atomic Subscript nodes across all rules, assumptions, and step ASTs
    for entry in step_asts:
        if "equations" in entry:
            entry["equations"] = [ctx.normalize_subscript_key(e) for e in entry["equations"]]
        if "claim" in entry:
            entry["claim"] = ctx.normalize_subscript_key(entry["claim"])
        if "left" in entry:
            entry["left"] = ctx.normalize_subscript_key(entry["left"])
        if "right" in entry:
            entry["right"] = ctx.normalize_subscript_key(entry["right"])

    # Build normalized rules
    rules: List[wl.Rule] = [
        wl.Rule(
            lhs=ctx.normalize_subscript_key(r.lhs),
            params=r.params,
            rhs=ctx.normalize_subscript_key(r.rhs),
        )
        for r in def_asts
    ]

    # Normalize assumptions and promote `name == value` equations to rules when safe
    norm_assums = [ctx.normalize_subscript_key(a) for a in assum_asts]
    defined_lhs_names = {r.lhs.name for r in rules if isinstance(r.lhs, wl.Sym)}
    eq_rules: List[wl.Rule] = []
    for a in norm_assums:
        if isinstance(a, wl.Call) and isinstance(a.head, wl.Sym) and a.head.name == "Equal" and len(a.args) == 2:
            lhs, rhs = a.args
            if isinstance(lhs, wl.Sym) and lhs.name not in defined_lhs_names and lhs.name not in wl.DOMAIN_NAMES:
                if not wl._ast_contains_sym(rhs, lhs.name):
                    eq_rules.append(wl.Rule(lhs=lhs, params=(), rhs=rhs))
                    defined_lhs_names.add(lhs.name)
    all_rules = rules + eq_rules
    circular = wl.rules_are_circular(all_rules)

    # Extract domain assumptions for Symbol creation
    assump_map = _extract_symbol_assumptions(assum_asts, ctx)
    direct_clash = _symbol_assumptions_clash(assump_map)
    if direct_clash:
        ctx.rebuild_symbols_with_assumptions({})
        assum_parts = []
        assum_state, trusted_parts = "clash", []
    else:
        ctx.rebuild_symbols_with_assumptions(assump_map)
        # Build SymPy assumption list (with definitions substituted)
        assum_parts = []
        if not circular:
            for a in norm_assums:
                sub_a = wl.substitute_ast(a, all_rules)
                try:
                    sp_a = ctx.to_sympy(sub_a, evaluate=True)
                    assum_parts.extend(_flatten_and(sp_a))
                except Exception:
                    continue
        assum_state, trusted_parts = _check_assumptions_consistency(assum_parts, rng, assump_map) if (not circular and assum_parts) else ("fine", [])

    # Build defsTeX & assumTeX using raw (unsubstituted) ASTs
    defs_tex: List[str] = []
    for r in rules:
        try:
            lhs_e = ctx.to_sympy(r.lhs, evaluate=False)
            rhs_e = ctx.to_sympy(r.rhs, evaluate=False)
            if r.params:
                args_e = [ctx.get_symbol(p) for p in r.params]
                defs_tex.append(f"{ctx.format_latex(lhs_e)}({', '.join(ctx.format_latex(a) for a in args_e)}) = {ctx.format_latex(rhs_e)}")
            else:
                defs_tex.append(f"{ctx.format_latex(lhs_e)} = {ctx.format_latex(rhs_e)}")
        except Exception:
            defs_tex.append("")

    assum_tex: List[str] = []
    for a in norm_assums:
        try:
            assum_tex.append(ctx.format_latex(ctx.to_sympy(a, evaluate=False)))
        except Exception:
            assum_tex.append("")

    def _is_simple_domain_assum(a: Any) -> bool:
        """True if this assumption AST is fully captured by `symbols(..., <kw>=True)` declarations."""
        if not isinstance(a, wl.Call) or not isinstance(a.head, wl.Sym):
            return False
        h = a.head.name
        if h == "Element" and len(a.args) == 2 and isinstance(a.args[1], wl.Sym):
            return a.args[1].name in {
                "Reals", "Integers", "Rationals", "Complexes",
                "PositiveReals", "NegativeReals", "NonNegativeReals", "NonPositiveReals",
                "PositiveIntegers", "NegativeIntegers", "NonNegativeIntegers", "NonPositiveIntegers",
            }
        if len(a.args) == 2 and h in ("Greater", "GreaterEqual", "Less", "LessEqual", "Unequal"):
            lhs, rhs = a.args
            if isinstance(lhs, wl.Sym) and isinstance(rhs, wl.Num) and rhs.raw in ("0", "0.0"):
                return True
            if isinstance(rhs, wl.Sym) and isinstance(lhs, wl.Num) and lhs.raw in ("0", "0.0"):
                return True
        return False

    def _build_pure_sympy_block(
        st: Dict[str, Any],
        include_imports: bool = False,
        aux_vars: Sequence[sp.Symbol] = (),
        print_expr: bool = False,
    ) -> Tuple[str, Optional[wl.PyCodeBuilder]]:
        """Build a compact, unexpanded, pure-SymPy verification block (Option A)."""
        defined_consts = {r.lhs.name for r in rules if not r.params and isinstance(r.lhs, wl.Sym)}
        defined_funcs = {r.lhs.name for r in rules if r.params and isinstance(r.lhs, wl.Sym)}

        # Collect raw ASTs belonging to this step
        step_raw: List[Any] = []
        eq_asts_local = st.get("equations") or []
        step_raw.extend(eq_asts_local)
        if "claim" in st and "left" not in st:
            step_raw.append(st["claim"])
        if "left" in st:
            step_raw.append(st["left"])
        if "right" in st:
            step_raw.append(st["right"])

        # Determine which rules are directly/transitively needed by this step
        needed_rule_names: Set[str] = set()
        queue_asts = list(step_raw)
        all_defined = defined_consts | defined_funcs
        while queue_asts:
            cur = queue_asts.pop()
            if isinstance(cur, wl.Sym):
                if cur.name in defined_consts and cur.name not in needed_rule_names:
                    needed_rule_names.add(cur.name)
                    for r in rules:
                        if isinstance(r.lhs, wl.Sym) and r.lhs.name == cur.name:
                            queue_asts.append(r.rhs)
            elif isinstance(cur, wl.Call):
                if isinstance(cur.head, wl.Sym) and cur.head.name in defined_funcs and cur.head.name not in needed_rule_names:
                    needed_rule_names.add(cur.head.name)
                    for r in rules:
                        if isinstance(r.lhs, wl.Sym) and r.lhs.name == cur.head.name:
                            queue_asts.append(r.rhs)
                queue_asts.append(cur.head)
                queue_asts.extend(cur.args)
            elif isinstance(cur, wl.Lst):
                queue_asts.extend(cur.items)

        used_rules = [r for r in rules if isinstance(r.lhs, wl.Sym) and r.lhs.name in needed_rule_names]

        # Collect free scalar symbols used by step + used definitions + extra relational assumptions
        sym_names_set: Set[str] = set()
        for ast in step_raw:
            sym_names_set.update(wl._collect_ast_symbols(ast, ctx, defined_funcs))
        for r in used_rules:
            r_syms = wl._collect_ast_symbols(r.rhs, ctx, defined_funcs)
            r_syms -= set(r.params)
            sym_names_set.update(r_syms)
        # Drop symbols that are defined constants (they get assigned by `name = expr`)
        free_raw_names = [n for n in sorted(sym_names_set) if n not in needed_rule_names and n not in defined_consts]
        # Also include transform symbols introduced by FourierTransform / LaplaceTransform
        for ts_name in sorted(s.name for s in ctx.transform_symbols.values()):
            if ts_name not in free_raw_names:
                free_raw_names.append(ts_name)

        # Keep declaration order natural: domain-constrained first, then others
        free_raw_names.sort(key=lambda n: (0 if assump_map.get(n) else 1, wl._to_safe_py_name(n, ctx)))

        builder = wl.PyCodeBuilder(ctx)
        # Pre-register user names so any collision with SymPy built-ins aliases the import cleanly
        for raw_n in free_raw_names:
            builder.register_user_name(raw_n)
        for r in used_rules:
            if isinstance(r.lhs, wl.Sym):
                builder.register_user_name(r.lhs.name, is_function=bool(r.params))

        # Check for any non-symbol assumptions (e.g. a > b, f(x) > g(x))
        extra_assums = [a for a in norm_assums if not _is_simple_domain_assum(a)]

        # Also handle uninterpreted functions in step/equations/assumptions
        undef_funcs: Set[str] = set()
        eq_solving_ode = bool(eq_asts_local) and "left" in st and "right" in st and any(
            isinstance(r.lhs, wl.Sym) and r.params for r in used_rules
        )
        t_syms_ast = [
            wl.Sym(n) for n in free_raw_names if n in ("t", "WL_tau", "x")
        ]
        def _find_undef_funcs(n: Any) -> None:
            if isinstance(n, wl.Call):
                if isinstance(n.head, wl.Sym):
                    h = n.head.name
                    if h in ("FourierTransform", "LaplaceTransform"):
                        return
                    if h == "Element":
                        return
                    if h not in wl.BUILTIN_FUNCS and h not in defined_funcs and h not in needed_rule_names:
                        undef_funcs.add(h)
                _find_undef_funcs(n.head)
                for a in n.args:
                    _find_undef_funcs(a)
            elif isinstance(n, wl.Lst):
                for item in n.items:
                    _find_undef_funcs(item)
        for ast in step_raw + extra_assums:
            _find_undef_funcs(ast)

        # Build body lines
        lines: List[str] = []
        lines.extend(wl.emit_symbol_declarations(free_raw_names, assump_map, ctx, builder))

        if undef_funcs:
            fn_fn = builder.use_sympy("Function")
            for uf in sorted(undef_funcs):
                uf_py = builder.register_user_name(uf, is_function=True)
                lines.append(f"{uf_py} = {fn_fn}('{uf_py}')")

        # For FourierTransform/LaplaceTransform steps, bind transform variables explicitly
        tvm: Dict[Tuple[str, str], str] = {}
        for (kind_t, h_t, _, _), tsym in ctx.transform_symbols.items():
            tvm[(kind_t, h_t)] = wl._to_safe_py_name(tsym.name, ctx)

        # Emit extra non-symbol assumptions as comments so all premises are visible
        for ea in extra_assums:
            lines.append(f"# Given: {builder.emit_expr(ea, 0, tvm)}")

        # Emit unexpanded definitions in topological order
        lines.extend(wl.emit_rule_definitions(used_rules, ctx, builder, tvm=tvm))

        # Final check expression
        tol = st.get("tolerance")
        if eq_asts_local:
            if "left" in st and "right" in st:
                eq_py = ", ".join(builder.emit_expr(ea, 0, tvm) for ea in eq_asts_local)
                left_py = builder.emit_expr(st["left"], 0, tvm)
                right_py = builder.emit_expr(st["right"], 0, tvm)
                unknowns_py = [left_py] + [wl._to_safe_py_name(a.name, ctx) for a in aux_vars]
                lines.append("")
                lines.append(f"eqs = [{eq_py}]")
                lines.append(f"sol = {builder.use_sympy('solve')}(eqs, [{', '.join(unknowns_py)}], dict=True)")
                check_line = f"{builder.use_sympy('simplify')}({builder.use_sympy('Eq')}(sol[0][{left_py}], {right_py}))"
                lines.append(f"print({check_line})" if print_expr else check_line)
            else:
                lines.append("")
                if len(eq_asts_local) == 1:
                    check_line = f"{builder.use_sympy('simplify')}({builder.emit_expr(eq_asts_local[0], 0, tvm)})"
                else:
                    eq_list = ", ".join(f"{builder.use_sympy('simplify')}({builder.emit_expr(ea, 0, tvm)})" for ea in eq_asts_local)
                    check_line = f"all(r == True for r in [{eq_list}])"
                lines.append(f"print({check_line})" if print_expr else check_line)
        elif "claim" in st and "left" not in st:
            lines.append("")
            check_line = f"{builder.use_sympy('simplify')}({builder.emit_expr(st['claim'], 0, tvm)})"
            lines.append(f"print({check_line})" if print_expr else check_line)
        elif "left" in st and "right" in st:
            left_py = builder.emit_expr(st["left"], 0, tvm)
            right_py = builder.emit_expr(st["right"], 0, tvm)
            lines.append("")
            if tol is not None:
                n_fn = builder.use_sympy("N")
                check_line = f"abs({n_fn}(({left_py}) - ({right_py}))) <= {float(tol):.12g}*max(abs({n_fn}({left_py})), abs({n_fn}({right_py})))"
            else:
                check_line = f"{builder.use_sympy('simplify')}({builder.use_sympy('Eq')}({left_py}, {right_py}))"
            lines.append(f"print({check_line})" if print_expr else check_line)

        body = "\n".join(lines).strip()
        if include_imports:
            header = builder.emit_imports()
            return (header + "\n\n" + body) if header else body, builder
        return body, builder

    def _build_standalone_check_script(results_list: Sequence[Dict[str, Any]]) -> str:
        """Build one self-contained runnable Python/SymPy script covering all steps."""
        defined_consts = {r.lhs.name for r in rules if not r.params and isinstance(r.lhs, wl.Sym)}
        defined_funcs = {r.lhs.name for r in rules if r.params and isinstance(r.lhs, wl.Sym)}
        all_raw: List[Any] = []
        for st in step_asts:
            all_raw.extend(st.get("equations") or [])
            if "claim" in st and "left" not in st:
                all_raw.append(st["claim"])
            if "left" in st:
                all_raw.append(st["left"])
            if "right" in st:
                all_raw.append(st["right"])
        sym_names_set: Set[str] = set()
        for ast in all_raw:
            sym_names_set.update(wl._collect_ast_symbols(ast, ctx, defined_funcs))
        for r in rules:
            r_syms = wl._collect_ast_symbols(r.rhs, ctx, defined_funcs)
            r_syms -= set(r.params)
            sym_names_set.update(r_syms)
        free_raw_names = [n for n in sorted(sym_names_set) if n not in defined_consts]
        for ts_name in sorted(s.name for s in ctx.transform_symbols.values()):
            if ts_name not in free_raw_names:
                free_raw_names.append(ts_name)
        free_raw_names.sort(key=lambda n: (0 if assump_map.get(n) else 1, wl._to_safe_py_name(n, ctx)))

        builder = wl.PyCodeBuilder(ctx)
        for raw_n in free_raw_names:
            builder.register_user_name(raw_n)
        for r in rules:
            if isinstance(r.lhs, wl.Sym):
                builder.register_user_name(r.lhs.name, is_function=bool(r.params))

        tvm: Dict[Tuple[str, str], str] = {}
        for (kind_t, h_t, _, _), tsym in ctx.transform_symbols.items():
            tvm[(kind_t, h_t)] = wl._to_safe_py_name(tsym.name, ctx)

        extra_assums = [a for a in norm_assums if not _is_simple_domain_assum(a)]
        undef_funcs: Set[str] = set()
        def _find_uf(n: Any) -> None:
            if isinstance(n, wl.Call):
                if isinstance(n.head, wl.Sym):
                    h = n.head.name
                    if h not in wl.BUILTIN_FUNCS and h not in defined_funcs and h not in defined_consts and h not in ("FourierTransform", "LaplaceTransform", "Element"):
                        undef_funcs.add(h)
                _find_uf(n.head)
                for a in n.args:
                    _find_uf(a)
            elif isinstance(n, wl.Lst):
                for item in n.items:
                    _find_uf(item)
        for ast in all_raw + extra_assums:
            _find_uf(ast)

        body_lines: List[str] = []
        body_lines.extend(wl.emit_symbol_declarations(free_raw_names, assump_map, ctx, builder))
        if undef_funcs:
            fn_fn = builder.use_sympy("Function")
            for uf in sorted(undef_funcs):
                uf_py = builder.register_user_name(uf, is_function=True)
                body_lines.append(f"{uf_py} = {fn_fn}('{uf_py}')")
        for ea in extra_assums:
            body_lines.append(f"# Given: {builder.emit_expr(ea, 0, tvm)}")
        body_lines.extend(wl.emit_rule_definitions(rules, ctx, builder, tvm=tvm))

        multi = len(step_asts) > 1
        for idx, (st, res) in enumerate(zip(step_asts, results_list)):
            body_lines.append("")
            if multi:
                body_lines.append(f"# Step {idx + 1}")
            eq_asts_local = st.get("equations") or []
            tol = st.get("tolerance")
            if eq_asts_local:
                if "left" in st and "right" in st:
                    eq_py = ", ".join(builder.emit_expr(ea, 0, tvm) for ea in eq_asts_local)
                    left_py = builder.emit_expr(st["left"], 0, tvm)
                    right_py = builder.emit_expr(st["right"], 0, tvm)
                    aux_list = res.get("_aux_vars", ())
                    unknowns_py = [left_py] + [wl._to_safe_py_name(a.name, ctx) for a in aux_list]
                    suffix = f"_{idx + 1}" if multi else ""
                    body_lines.append(f"eqs{suffix} = [{eq_py}]")
                    body_lines.append(f"sol{suffix} = {builder.use_sympy('solve')}(eqs{suffix}, [{', '.join(unknowns_py)}], dict=True)")
                    expr_line = f"{builder.use_sympy('simplify')}({builder.use_sympy('Eq')}(sol{suffix}[0][{left_py}], {right_py}))"
                    body_lines.append(f"print({expr_line})")
                else:
                    if len(eq_asts_local) == 1:
                        expr_line = f"{builder.use_sympy('simplify')}({builder.emit_expr(eq_asts_local[0], 0, tvm)})"
                    else:
                        eq_list = ", ".join(f"{builder.use_sympy('simplify')}({builder.emit_expr(ea, 0, tvm)})" for ea in eq_asts_local)
                        expr_line = f"all(r == True for r in [{eq_list}])"
                    body_lines.append(f"print({expr_line})")
            elif "claim" in st and "left" not in st:
                body_lines.append(f"print({builder.use_sympy('simplify')}({builder.emit_expr(st['claim'], 0, tvm)}))")
            elif "left" in st and "right" in st:
                left_py = builder.emit_expr(st["left"], 0, tvm)
                right_py = builder.emit_expr(st["right"], 0, tvm)
                if tol is not None:
                    n_fn = builder.use_sympy("N")
                    expr_line = f"abs({n_fn}(({left_py}) - ({right_py}))) <= {float(tol):.12g}*max(abs({n_fn}({left_py})), abs({n_fn}({right_py})))"
                else:
                    expr_line = f"{builder.use_sympy('simplify')}({builder.use_sympy('Eq')}({left_py}, {right_py}))"
                body_lines.append(f"print({expr_line})")

        header = builder.emit_imports()
        return (header + "\n\n" + "\n".join(body_lines).strip()) if header else "\n".join(body_lines).strip()

    def check_one(st: Dict[str, Any]) -> Dict[str, Any]:
        start = time.monotonic()
        tol = st.get("tolerance")
        if tol is not None:
            tol = float(tol)
        eq_asts = st.get("equations") or []
        is_claim = "claim" in st and "left" not in st
        is_equation = "left" in st and "right" in st

        statement = ""
        decided = ""
        asked = False
        eval_expr = ""
        eval_out = ""
        read_left = ""
        read_right = ""
        used_left = ""
        used_right = ""
        worked_tex = ""
        solved_tex = ""
        given_tex: List[str] = []

        def make_answer(tag: str, extra: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
            out: Dict[str, Any] = {
                "tag": tag,
                "statement": statement,
                "decided": decided,
                "asWritten": asked,
                "evaluated": eval_expr,
                "evaluatedResult": eval_out,
                "readLeft": read_left,
                "readRight": read_right,
                "usedLeft": used_left,
                "usedRight": used_right,
                "givenTeX": given_tex,
                "solvedTeX": solved_tex,
                "workedTeX": worked_tex,
                "seconds": round(time.monotonic() - start, 2),
            }
            if extra:
                out.update(extra)
            return out

        # Render readLeft / readRight / givenTeX before substitution
        try:
            if is_claim:
                read_left = ctx.format_latex(ctx.to_sympy(st["claim"], evaluate=False))
            elif is_equation:
                read_left = ctx.format_latex(ctx.to_sympy(st["left"], evaluate=False))
                read_right = ctx.format_latex(ctx.to_sympy(st["right"], evaluate=False))
        except Exception:
            pass
        for ea in eq_asts:
            try:
                given_tex.append(ctx.format_latex(ctx.to_sympy(ea, evaluate=False)))
            except Exception:
                given_tex.append("")

        if circular:
            return make_answer("CIRCULAR")
        if assum_state == "clash":
            return make_answer("CONTRADICTORY")
        if time.monotonic() > deadline:
            return make_answer("OUT_OF_TIME")

        # Handle equation-solving / governing-equation checks
        if eq_asts:
            # Substitute definitions into equations and build worked list
            worked_eqs: List[sp.Equality] = []
            auto_false = False
            for ea in eq_asts:
                sub_ea = wl.substitute_ast(ea, all_rules)
                sp_ea = ctx.to_sympy(sub_ea, evaluate=True)
                if isinstance(sp_ea, sp.Equality):
                    worked_eqs.append(sp_ea)
                elif sp_ea is sp.true or sp_ea is True:
                    worked_eqs.append(sp.Eq(sp.Integer(0), sp.Integer(0), evaluate=False))
                elif sp_ea is sp.false or sp_ea is False:
                    auto_false = True
                    worked_eqs.append(sp.Eq(sp.Integer(1), sp.Integer(0), evaluate=False))
                else:
                    return make_answer("UNSOLVED")

            worked_tex = r",\quad ".join(ctx.format_latex(eq) for eq in worked_eqs)

            # Case A: Equations only (e.g. ansatz substituted into ODE, left & right empty)
            if not is_equation and not is_claim:
                eval_expr, _ = _build_pure_sympy_block(st)
                if auto_false:
                    eval_out = "False"
                    return make_answer("FALSE" if assum_state == "fine" else "INCONCLUSIVE")
                diffs = [eq.lhs - eq.rhs for eq in worked_eqs]
                simp = _simplify_zero(diffs, timeout_s=min(6.0, max(0.5, deadline - time.monotonic())))
                if simp is True:
                    eval_out = "True"
                    return make_answer("VERIFIED" if assum_state == "fine" else "UNSURE_ASSUMPTIONS")
                # Numerical fallback on equation residuals
                vars_list = _free_vars(diffs)
                ok = 0
                for _ in range(8 if vars_list else 1):
                    pt = _draw_point(vars_list, assump_map, rng)
                    if all(_eval_pred(p, pt) is not False for p in assum_parts):
                        vals = [_eval_numeric(d, pt) for d in diffs]
                        if all(v is not None for v in vals):
                            if all(abs(v) <= mpmath.mpf("1e-9") for v in vals):
                                ok += 1
                            else:
                                used_left = ctx.format_display(diffs[0])
                                used_right = "0"
                                eval_out = "False"
                                return make_answer("COUNTEREXAMPLE", {
                                    "at": ", ".join(f"{ctx.format_display(k)} = {mpmath.nstr(mpmath.re(v), 6)}" for k, v in pt.items() if k in vars_list),
                                    "leftValue": _format_mp(vals[0]),
                                    "rightValue": "0",
                                })
                if ok > 0:
                    eval_out = f"True (sampled at {ok} point{'s' if ok != 1 else ''})"
                    return make_answer("NUMERIC_OK", {"points": ok, "only": ""})
                eval_out = "Undecided"
                return make_answer("INCONCLUSIVE")

            # Case B: Solve equations for `left` symbol and compare against `right`
            if is_equation:
                if st["left"] == st["right"]:
                    return make_answer("SAME_TEXT")
                lhs_raw = ctx.to_sympy(wl.substitute_ast(st["left"], all_rules), evaluate=True)
                rhs_expr = ctx.to_sympy(wl.substitute_ast(st["right"], all_rules), evaluate=True)
                if not _is_plain_symbol(lhs_raw):
                    return make_answer("UNSOLVED")
                name = lhs_raw

                # Choose auxiliary unknowns to eliminate alongside `name`
                formula_vars = set(_free_vars([rhs_expr]))
                eq_vars = [v for v in _free_vars(worked_eqs) if v not in formula_vars and v != name]
                import itertools
                need_aux = max(0, len(worked_eqs) - 1)
                best_sol = None
                best_score = None
                best_aux: Tuple[sp.Symbol, ...] = ()
                for k in range(need_aux, -1, -1):
                    for combo in itertools.combinations(eq_vars, k):
                        unknowns = [name] + list(combo)
                        try:
                            sol = sp.solve(worked_eqs, unknowns, dict=True)
                        except Exception:
                            sol = []
                        if sol and name in sol[0]:
                            cand = sol[0][name]
                            if not (cand.free_symbols & set(unknowns)):
                                extra_count = len(set(_free_vars([cand])) - formula_vars)
                                score = (extra_count, len(combo))
                                if best_score is None or score < best_score:
                                    best_score = score
                                    best_sol = cand
                                    best_aux = combo
                                if extra_count == 0:
                                    break
                    if best_score is not None and best_score[0] == 0:
                        break

                statement, _ = _build_pure_sympy_block(st, aux_vars=best_aux)
                asked = True

                if best_sol is None:
                    decided = "Undecided"
                    return make_answer("UNSOLVED", {"_aux_vars": best_aux})

                # Check whether a free parameter can vanish and break uniqueness
                vanishing = _check_equations_non_vanishing(name, worked_eqs, best_sol, best_aux, assum_parts, assump_map)

                diff = sp.simplify(best_sol - rhs_expr)
                agrees = _simplify_zero(diff, timeout_s=min(5.0, max(0.5, deadline - time.monotonic())))
                if agrees is True:
                    if vanishing is not None:
                        decided = "False"
                        cond_tex = rf"{ctx.format_latex(vanishing)} \neq 0"
                        return make_answer("FAILS_AT", {
                            "condition": f"{ctx.format_display(vanishing)} != 0",
                            "conditionTeX": cond_tex,
                            "_aux_vars": best_aux,
                        })
                    decided = "True"
                    return make_answer("VERIFIED" if assum_state == "fine" else "UNSURE_ASSUMPTIONS", {"_aux_vars": best_aux})

                # Mismatch: expose solved expression and fall through to comparison/diagnostics
                decided = "False"
                solved_tex = ctx.format_latex(best_sol)
                lhs_expr = best_sol
                used_left = ctx.format_display(lhs_expr)
                used_right = ctx.format_display(rhs_expr)
                vars_list = _free_vars([lhs_expr, rhs_expr] + assum_parts)
                own = _free_vars([lhs_expr, rhs_expr])
                for _ in range(10 if own else 1):
                    pt = _draw_point(vars_list, assump_map, rng)
                    if all(_eval_pred(p, pt) is not False for p in assum_parts):
                        lv = _eval_numeric(lhs_expr, pt)
                        rv = _eval_numeric(rhs_expr, pt)
                        ok = _compare_numeric(lv, rv, tolerance=tol)
                        if ok is False:
                            diag = _diagnose_counterexample(lhs_expr, rhs_expr, lv, rv, own, vars_list, assump_map, assum_parts, rng, ctx)
                            extra = {
                                "at": ", ".join(f"{ctx.format_display(k)} = {mpmath.nstr(mpmath.re(v), 6)}" for k, v in pt.items() if k in own),
                                "leftValue": _format_mp(lv),
                                "rightValue": _format_mp(rv),
                                "_aux_vars": best_aux,
                            }
                            extra.update(diag)
                            return make_answer("COUNTEREXAMPLE", extra)
                return make_answer("FALSE", {"_aux_vars": best_aux})

        # Claim step (inequality or boolean statement)
        if is_claim:
            eval_expr, _ = _build_pure_sympy_block(st)
            claim_ast = wl.substitute_ast(st["claim"], all_rules)
            claim_expr = ctx.to_sympy(claim_ast, evaluate=True)
            if claim_expr is sp.true or claim_expr is True:
                eval_out = "True"
                return make_answer("VERIFIED" if assum_state == "fine" else "UNSURE_ASSUMPTIONS")
            if claim_expr is sp.false or claim_expr is False:
                eval_out = "False"
                return make_answer("FALSE" if assum_state == "fine" else "INCONCLUSIVE")
            # Try numeric evaluation of claim
            vars_list = _free_vars([claim_expr] + assum_parts)
            ok_count = 0
            for _ in range(12 if vars_list else 1):
                pt = _draw_point(vars_list, assump_map, rng)
                if all(_eval_pred(p, pt) is not False for p in assum_parts):
                    v = _eval_pred(claim_expr, pt)
                    if v is True:
                        ok_count += 1
                    elif v is False:
                        eval_out = "False"
                        return make_answer("COUNTEREXAMPLE", {
                            "at": ", ".join(f"{ctx.format_display(k)} = {mpmath.nstr(mpmath.re(val), 6)}" for k, val in pt.items() if k in vars_list),
                            "leftValue": "False",
                            "rightValue": "True",
                        })
            if ok_count > 0:
                eval_out = f"True (sampled at {ok_count} point{'s' if ok_count != 1 else ''})"
                return make_answer("NUMERIC_OK", {"points": ok_count, "only": ""})
            eval_out = "Undecided"
            return make_answer("INCONCLUSIVE")

        # Standard equality step: left == right
        if not is_equation:
            return make_answer("INCONCLUSIVE")

        if st["left"] == st["right"]:
            return make_answer("SAME_TEXT")

        eval_expr, _ = _build_pure_sympy_block(st)

        lhs_sub_ast = wl.substitute_ast(st["left"], all_rules)
        rhs_sub_ast = wl.substitute_ast(st["right"], all_rules)
        if lhs_sub_ast == rhs_sub_ast:
            eval_out = "True"
            return make_answer("BY_DEFINITION")

        lhs_expr = ctx.to_sympy(lhs_sub_ast, evaluate=True)
        rhs_expr = ctx.to_sympy(rhs_sub_ast, evaluate=True)
        used_left = ctx.format_display(lhs_expr)
        used_right = ctx.format_display(rhs_expr)

        # Evaluate integrals/sums symbolically with timeout; keep inert on failure/timeout
        def try_doit(e: Any) -> Any:
            if not hasattr(e, "atoms") or not e.atoms(sp.Integral, sp.Sum, sp.Product):
                return e
            res = _with_timeout(min(5.0, max(0.5, deadline - time.monotonic())), lambda: e.doit(), default=e)
            return res

        lhs_eval = try_doit(lhs_expr)
        rhs_eval = try_doit(rhs_expr)

        # Check undefined values (excluding inside inert Integral/Sum/Product)
        def has_bad(e: Any) -> bool:
            if isinstance(e, (sp.Integral, sp.Sum, sp.Product)):
                return False
            if e is sp.nan or e is sp.zoo or e is sp.oo or e is -sp.oo:
                return True
            return any(has_bad(a) for a in getattr(e, "args", ()))

        if has_bad(lhs_eval) or has_bad(rhs_eval):
            return make_answer("UNDEFINED")

        # Shape check for matrices/lists
        if isinstance(lhs_eval, sp.MatrixBase) and isinstance(rhs_eval, sp.MatrixBase) and lhs_eval.shape != rhs_eval.shape:
            return make_answer("SHAPES")
        if isinstance(lhs_eval, list) and isinstance(rhs_eval, list) and len(lhs_eval) != len(rhs_eval):
            return make_answer("SHAPES")

        if lhs_eval == rhs_eval:
            eval_out = "True"
            return make_answer("VERIFIED" if assum_state == "fine" else "UNSURE_ASSUMPTIONS")

        # Check BY_ASSUMPTION
        for p in assum_parts:
            if isinstance(p, sp.Equality) and ((p.lhs == lhs_eval and p.rhs == rhs_eval) or (p.lhs == rhs_eval and p.rhs == lhs_eval)):
                eval_out = "True"
                return make_answer("BY_ASSUMPTION")

        rough = bool(
            (hasattr(lhs_eval, "atoms") and lhs_eval.atoms(sp.Integral, sp.Sum, sp.Product))
            or (hasattr(rhs_eval, "atoms") and rhs_eval.atoms(sp.Integral, sp.Sum, sp.Product))
        )

        # Symbolic check
        if isinstance(lhs_eval, sp.MatrixBase) and isinstance(rhs_eval, sp.MatrixBase):
            diff: Any = lhs_eval - rhs_eval
        elif isinstance(lhs_eval, list) and isinstance(rhs_eval, list):
            diff = [a - b for a, b in zip(lhs_eval, rhs_eval)]
        else:
            diff = lhs_eval - rhs_eval

        if tol is None and not rough:
            # Apply explicit sign facts from assumptions (e.g. BesselJ[1, x] > 2 => Abs[BesselJ[1, x]] = BesselJ[1, x])
            abs_rules = {}
            for p in assum_parts:
                if isinstance(p, (sp.StrictGreaterThan, sp.GreaterThan)) and p.rhs.is_number:
                    try:
                        if float(p.rhs.evalf()) >= 0:
                            abs_rules[sp.Abs(p.lhs)] = p.lhs
                    except Exception:
                        pass
                elif isinstance(p, (sp.StrictLessThan, sp.LessThan)) and p.rhs.is_number:
                    try:
                        if float(p.rhs.evalf()) <= 0:
                            abs_rules[sp.Abs(p.lhs)] = -p.lhs
                    except Exception:
                        pass
                elif isinstance(p, (sp.StrictLessThan, sp.LessThan)) and p.lhs.is_number:
                    try:
                        if float(p.lhs.evalf()) >= 0:
                            abs_rules[sp.Abs(p.rhs)] = p.rhs
                    except Exception:
                        pass
                elif isinstance(p, (sp.StrictGreaterThan, sp.GreaterThan)) and p.lhs.is_number:
                    try:
                        if float(p.lhs.evalf()) <= 0:
                            abs_rules[sp.Abs(p.rhs)] = -p.rhs
                    except Exception:
                        pass
            diff_for_simp = diff.subs(abs_rules) if (abs_rules and hasattr(diff, "subs")) else diff
            simp = _simplify_zero(diff_for_simp, timeout_s=min(5.0, max(0.5, deadline - time.monotonic())))
            if simp is True:
                eval_out = "True"
                if assum_state == "fine":
                    return make_answer("VERIFIED")
                # Check if identity holds from trusted assumptions alone (rebuild without untrusted assumptions)
                safe_ctx = wl.WLContext(assumptions={
                    k: v for k, v in assump_map.items()
                    if any(isinstance(tp, sp.Function) and tp.func.__name__ == "Element" and str(tp.args[0]) == k for tp in trusted_parts)
                })
                safe_ctx.running_sub_bases = ctx.running_sub_bases
                safe_ctx.subscript_map = ctx.subscript_map
                try:
                    sl = safe_ctx.to_sympy(lhs_sub_ast, evaluate=True)
                    sr = safe_ctx.to_sympy(rhs_sub_ast, evaluate=True)
                    if _simplify_zero(sl - sr, timeout_s=2.0) is True:
                        return make_answer("VERIFIED")
                except Exception:
                    pass
                return make_answer("UNSURE_ASSUMPTIONS")
            if simp is not None and simp is not False:
                # ConditionalExpression-like Piecewise condition
                cond_disp = ctx.format_display(simp)
                eval_out = f"False (holds for {cond_disp})"
                return make_answer("HOLDS_IF", {
                    "condition": cond_disp,
                    "conditionTeX": ctx.format_latex(simp),
                })
            eval_out = "Undecided"

        # 4-stage seeded numerical sampling
        own = _free_vars([lhs_eval, rhs_eval])
        # Sum/Product upper limits are counted integers
        counted: Set[sp.Symbol] = set()
        for e in (lhs_eval, rhs_eval):
            if hasattr(e, "atoms"):
                for sp_op in e.atoms(sp.Sum, sp.Product):
                    for lim in sp_op.limits:
                        if len(lim) == 3:
                            counted.update(lim[2].free_symbols)
                            counted.update(lim[1].free_symbols)
        for c in counted:
            assump_map.setdefault(c.name, {})["integer"] = True

        vars_list = _free_vars([lhs_eval, rhs_eval] + assum_parts)
        reals: Set[sp.Symbol] = {
            v for v in vars_list
            if (p := assump_map.get(v.name, {})).get("real") or p.get("positive") or p.get("negative") or p.get("nonnegative") or p.get("nonpositive") or p.get("integer")
        }
        neg_only: Set[sp.Symbol] = {v for v in vars_list if assump_map.get(v.name, {}).get("negative")}
        pos_only: Set[sp.Symbol] = {v for v in vars_list if assump_map.get(v.name, {}).get("positive") or assump_map.get(v.name, {}).get("nonnegative")}
        open_vars = [v for v in own if v not in reals and v not in counted]
        signed_vars = [v for v in own if v in reals and v not in counted and v not in neg_only and v not in pos_only]

        def sample(flips: Sequence[sp.Symbol], turned: Sequence[sp.Symbol]) -> Tuple[int, Optional[Tuple[Dict[sp.Symbol, Any], List[sp.Symbol], Any, Any]]]:
            if flips:
                groups: List[List[sp.Symbol]] = [[f] for f in flips] + [list(flips)]
            else:
                groups = [[]]
            target = 1 if not own else max(4 if rough else 8, len(groups))
            count = 0
            tries = 0
            t_lim = min(10.0 if rough else 4.0, max(0.5, deadline - time.monotonic()))
            t_end = time.monotonic() + t_lim
            while count < target and tries < 100 and time.monotonic() < t_end:
                tries += 1
                grp = groups[(tries - 1) % len(groups)]
                pt = _draw_point(vars_list, assump_map, rng, flipped=frozenset(grp), turned=frozenset(turned))
                if any(_eval_pred(p, pt) is False for p in assum_parts):
                    continue
                lv = _eval_numeric(lhs_eval, pt)
                rv = _eval_numeric(rhs_eval, pt)
                ok = _compare_numeric(lv, rv, tolerance=tol)
                if ok is None:
                    continue
                if ok:
                    count += 1
                else:
                    return count, (pt, grp, lv, rv)
            return count, None

        def point_info(bad: Tuple[Dict[sp.Symbol, Any], List[sp.Symbol], Any, Any]) -> Dict[str, str]:
            pt, _, lv, rv = bad
            return {
                "at": "" if not own else ", ".join(
                    f"{ctx.format_display(k)} = {_format_mp(_mp_eval(v) or v)}"
                    for k, v in pt.items() if k in own
                ),
                "leftValue": _format_mp(lv),
                "rightValue": _format_mp(rv),
            }

        def cond_info(syms: Sequence[sp.Symbol], kind: str) -> Dict[str, Any]:
            if kind == "nonneg":
                cond = sp.And(*[sp.Ge(s, 0) for s in syms]) if len(syms) > 1 else sp.Ge(syms[0], 0)
                # Symbolically confirm if possible
                proved = False
                try:
                    test_syms = {s: sp.Symbol(s.name, nonnegative=True) for s in syms}
                    sl = lhs_eval.subs(test_syms)
                    sr = rhs_eval.subs(test_syms)
                    proved = _simplify_zero(sl - sr, timeout_s=1.5) is True
                except Exception:
                    pass
                return {
                    "condition": ctx.format_display(cond),
                    "conditionTeX": ctx.format_latex(cond),
                    "conditionProved": proved,
                }
            else:
                tex = ", ".join(rf"{ctx.format_latex(s)} \in \mathbb{{R}}" for s in syms)
                disp = ", ".join(f"Element[{ctx.format_display(s)}, Reals]" for s in syms)
                return {"condition": disp, "conditionTeX": tex, "conditionProved": False}

        # Stage 1: Positive values
        ok_pos, bad = sample([], [])
        if bad is not None:
            eval_out = "False"
            info = point_info(bad)
            if not rough:
                info.update(_diagnose_counterexample(lhs_eval, rhs_eval, bad[2], bad[3], own, vars_list, assump_map, assum_parts, rng, ctx))
            return make_answer("COUNTEREXAMPLE", info)

        # Stage 2: Signed values for real symbols without fixed sign
        ok_signed = 0
        if signed_vars:
            ok_signed, bad = sample(signed_vars, [])
            if bad is not None:
                eval_out = "False"
                info = point_info(bad)
                if not rough:
                    info.update(_diagnose_counterexample(lhs_eval, rhs_eval, bad[2], bad[3], own, vars_list, assump_map, assum_parts, rng, ctx))
                if ok_pos > 0:
                    info.update(cond_info(bad[1], "nonneg"))
                return make_answer("COUNTEREXAMPLE", info)

        # Stage 3: Negative values for open symbols
        ok_real = 0
        if open_vars:
            ok_real, bad = sample(open_vars + signed_vars, [])
            if bad is not None:
                info = point_info(bad)
                if ok_pos + ok_signed == 0:
                    eval_out = "False"
                    return make_answer("COUNTEREXAMPLE", info)
                blamed = [s for s in bad[1] if s in open_vars] or bad[1]
                c_info = cond_info(blamed, "nonneg")
                eval_out = f"False (holds for {c_info['condition']})"
                info.update(c_info)
                return make_answer("CONDITIONAL", info)

        # Stage 4: Complex values for open symbols
        ok_complex = 0
        if open_vars:
            ok_complex, bad = sample(signed_vars, open_vars)
            if bad is not None:
                info = point_info(bad)
                if ok_pos + ok_signed + ok_real == 0:
                    eval_out = "False"
                    return make_answer("COUNTEREXAMPLE", info)
                c_info = cond_info(open_vars, "real")
                eval_out = f"False (holds for {c_info['condition']})"
                info.update(c_info)
                return make_answer("CONDITIONAL", info)

        total_ok = ok_pos + ok_signed + ok_real + ok_complex
        if total_ok > 0:
            only = ""
            if (signed_vars and ok_signed == 0) or (open_vars and ok_real == 0):
                only = "positive"
            elif open_vars and ok_complex == 0:
                only = "real"
            eval_out = "True (within tolerance)" if tol is not None else f"True (sampled at {total_ok} point{'s' if total_ok != 1 else ''})"
            return make_answer("NUMERIC_OK", {"points": total_ok, "only": only})
        eval_out = "Undecided"
        return make_answer("INCONCLUSIVE")

    results = [check_one(st) for st in step_asts]
    if results:
        standalone = _build_standalone_check_script(results)
        for r in results:
            r.pop("_aux_vars", None)
        results[0]["defsTeX"] = defs_tex
        results[0]["assumTeX"] = assum_tex
        results[0]["standaloneScript"] = standalone
    return results


def run_check(payload: Dict[str, Any], time_limit: int = 90) -> Any:
    deadline = time.monotonic() + max(5.0, float(time_limit) - 5.0)
    if "passes" in payload:
        out = []
        for p in payload["passes"]:
            out.append(_run_single_pass(
                p.get("definitions", []),
                p.get("assumptions", []),
                p.get("steps", []),
                deadline=deadline,
            ))
        return out
    return _run_single_pass(
        payload.get("definitions", []),
        payload.get("assumptions", []),
        payload.get("steps", []),
        deadline=deadline,
    )
