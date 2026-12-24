"""SymPy + NumPy + Matplotlib plotting engine mirroring plot.wl's JSON contract."""
from __future__ import annotations

import base64
import io
import math
import re
from typing import Any, Dict, List, Optional, Sequence, Tuple

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from mpl_toolkits.mplot3d import Axes3D  # noqa: F401
import numpy as np
import sympy as sp

import wl_to_sympy as wl


def _eval_scalar_float(expr: Any) -> Optional[float]:
    try:
        val = complex(sp.N(expr))
        if math.isfinite(val.real) and abs(val.imag) <= 1e-10 * (abs(val.real) + 1.0):
            return float(val.real)
    except Exception:
        pass
    return None


def _eval_array(expr: sp.Expr, vars_syms: Sequence[sp.Symbol], grids: Sequence[np.ndarray]) -> np.ndarray:
    """Safely evaluate a SymPy expression over NumPy arrays, falling back point-by-point for special functions."""
    try:
        fn = sp.lambdify(vars_syms, expr, modules=["numpy", "scipy"])
    except Exception:
        try:
            fn = sp.lambdify(vars_syms, expr, modules=["numpy"])
        except Exception:
            fn = None

    if fn is not None:
        try:
            with np.errstate(all="ignore"):
                out = fn(*grids)
            arr = np.asarray(out)
            if arr.ndim == 0:
                arr = np.full_like(grids[0], arr.item(), dtype=np.complex128 if np.iscomplexobj(arr) else np.float64)
            return arr
        except Exception:
            pass

    # Point-by-point fallback via mpmath/complex evalf
    shape = grids[0].shape
    flat_grids = [g.ravel() for g in grids]
    out_list: List[complex] = []
    fn_mp = None
    try:
        fn_mp = sp.lambdify(vars_syms, expr, modules=["mpmath"])
    except Exception:
        pass
    for idx in range(flat_grids[0].size):
        args = [float(fg[idx]) for fg in flat_grids]
        try:
            if fn_mp is not None:
                v = complex(fn_mp(*args))
            else:
                v = complex(expr.subs(dict(zip(vars_syms, args))).evalf(15))
            if not (math.isfinite(v.real) and math.isfinite(v.imag)):
                v = complex(np.nan, np.nan)
        except Exception:
            v = complex(np.nan, np.nan)
        out_list.append(v)
    arr = np.array(out_list, dtype=np.complex128).reshape(shape)
    if np.all(np.isnan(arr.imag) | (np.abs(arr.imag) <= 1e-12 * (np.abs(arr.real) + 1.0))):
        return arr.real
    return arr


def _smart_ylim(arrays: Sequence[np.ndarray]) -> Optional[Tuple[float, float]]:
    vals = []
    for a in arrays:
        r = np.asarray(a, dtype=np.float64)
        finite = r[np.isfinite(r)]
        if finite.size:
            vals.append(finite)
    if not vals:
        return None
    all_v = np.concatenate(vals)
    lo, hi = float(np.min(all_v)), float(np.max(all_v))
    p2, p50, p98 = [float(x) for x in np.percentile(all_v, [2, 50, 98])]
    span_robust = max(p98 - p2, 1e-12)
    if (hi - lo) > 20.0 * span_robust + 1e-12:
        pad = 0.08 * span_robust
        return (p2 - pad, p98 + pad)
    return None


def _strip_math_dollars(s: str) -> str:
    s = s.strip()
    if len(s) >= 2 and s[0] == "$" and s[-1] == "$":
        return s[1:-1].strip()
    return s


def _latex_from_mathtext(label: str) -> str:
    tex = _strip_math_dollars(label)
    tex = re.sub(r"\\mathrm\{([^}]+)\}", r"\\operatorname{\1}", tex)
    return tex


_GREEK_UNICODE = {
    "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε",
    "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
    "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "rho": "ρ", "sigma": "σ",
    "tau": "τ", "upsilon": "υ", "phi": "φ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
    "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π",
    "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
}


def _plain_label_from_tex(tex: str) -> str:
    s = _strip_math_dollars(tex)
    s = re.sub(r"\\(?:mathrm|operatorname|text)\{([^}]+)\}", r"\1", s)
    s = re.sub(r"\\left|\\right", "", s)
    s = re.sub(r"\\([A-Za-z]+)", lambda m: _GREEK_UNICODE.get(m.group(1), m.group(1)), s)
    s = re.sub(r"\bcap([A-Z])\b", r"\1", s)
    s = s.replace("{", "").replace("}", "")
    return s.strip()


def _safe_float(v: float) -> Optional[float]:
    try:
        f = float(v)
        if math.isfinite(f) and abs(f) < 1e100:
            return f
    except Exception:
        pass
    return None


def _build_line_series_data(
    xs_base: np.ndarray,
    y_arrays_base: Sequence[np.ndarray],
    plotted_exprs: Sequence[sp.Expr],
    var_syms: Sequence[sp.Symbol],
    plain_labels: Sequence[str],
    latex_labels: Sequence[str],
    x_label: str,
    x_latex: str,
    lo: float,
    hi: float,
    log_x: bool,
    log_y: bool,
) -> Optional[Dict[str, Any]]:
    curve_pairs: List[Tuple[np.ndarray, np.ndarray]] = []
    all_valid_y: List[np.ndarray] = []

    for expr, ys_raw in zip(plotted_exprs, y_arrays_base):
        xs = np.asarray(xs_base, dtype=np.float64)
        ys = np.asarray(ys_raw, dtype=np.float64)
        mask = np.isfinite(xs) & np.isfinite(ys) & (np.abs(ys) < 1e100)
        if log_x:
            mask &= xs > 0
        if log_y:
            mask &= ys > 0
        finite_y = ys[mask]
        if finite_y.size >= 2:
            p2, p98 = [float(v) for v in np.percentile(finite_y, [2, 98])]
            span_r = max(p98 - p2, 1e-12)
        else:
            span_r = 1.0

        steep: List[Tuple[float, int]] = []
        for k in range(xs.size - 1):
            ok0 = bool(np.isfinite(ys[k]) and abs(ys[k]) < 1e100 and (not log_y or ys[k] > 0))
            ok1 = bool(np.isfinite(ys[k + 1]) and abs(ys[k + 1]) < 1e100 and (not log_y or ys[k + 1] > 0))
            if ok0 and ok1:
                dy = abs(float(ys[k + 1] - ys[k]))
                if dy > 0.05 * span_r:
                    steep.append((dy, k))
            elif ok0 or ok1:
                steep.append((1e6 * span_r, k))

        if steep:
            steep.sort(key=lambda item: item[0], reverse=True)
            chosen = [k for _, k in steep[:40]]
            extra_pts: List[float] = []
            for k in chosen:
                x0, x1 = float(xs[k]), float(xs[k + 1])
                if log_x and x0 > 0 and x1 > 0:
                    lx0, lx1 = math.log(x0), math.log(x1)
                    extra_pts.extend([math.exp(lx0 + (lx1 - lx0) * j / 5.0) for j in range(1, 5)])
                else:
                    extra_pts.extend([x0 + (x1 - x0) * j / 5.0 for j in range(1, 5)])
            if extra_pts:
                ex = np.asarray(extra_pts, dtype=np.float64)
                ey = np.real(_eval_array(expr, var_syms, [ex])).astype(np.float64)
                xs = np.concatenate([xs, ex])
                ys = np.concatenate([ys, ey])
                order = np.argsort(xs, kind="mergesort")
                xs = xs[order]
                ys = ys[order]

        if np.any(mask):
            all_valid_y.append(ys_raw[mask].astype(np.float64))
        curve_pairs.append((xs, ys))

    if not all_valid_y:
        return None
    all_v = np.concatenate(all_valid_y)
    lo_y, hi_y = float(np.min(all_v)), float(np.max(all_v))
    if log_y:
        if lo_y <= 0 or hi_y <= 0:
            return None
        y_min, y_max = (lo_y / 2.0, hi_y * 2.0) if hi_y <= lo_y else (lo_y / 1.1, hi_y * 1.1)
    else:
        p2, p98 = [float(v) for v in np.percentile(all_v, [2, 98])]
        span_r = max(p98 - p2, 1e-12)
        if (hi_y - lo_y) > 20.0 * span_r + 1e-12:
            y_min, y_max = p2 - 0.08 * span_r, p98 + 0.08 * span_r
        elif hi_y <= lo_y:
            pad = max(abs(lo_y) * 0.1, 1.0)
            y_min, y_max = lo_y - pad, hi_y + pad
        else:
            pad = 0.04 * (hi_y - lo_y)
            y_min, y_max = lo_y - pad, hi_y + pad

    y_span = max(y_max - y_min, 1e-12)
    y_mid = 0.5 * (y_min + y_max)

    series_out: List[Dict[str, Any]] = []
    for (xs, ys), plbl, ltex in zip(curve_pairs, plain_labels, latex_labels):
        segs: List[List[List[float]]] = []
        cur: List[List[float]] = []
        prev_y: Optional[float] = None
        for x_raw, y_raw in zip(xs.tolist(), ys.tolist()):
            xf = _safe_float(x_raw)
            yf = _safe_float(y_raw)
            if (
                xf is None
                or yf is None
                or (log_x and xf <= 0)
                or (log_y and yf <= 0)
                or (not log_y and (yf < y_min - 5.0 * y_span or yf > y_max + 5.0 * y_span))
            ):
                if len(cur) >= 2:
                    segs.append(cur)
                cur = []
                prev_y = None
                continue
            break_now = False
            if prev_y is not None:
                if log_y:
                    break_now = abs(math.log10(yf) - math.log10(prev_y)) > 3.0
                else:
                    dy = abs(yf - prev_y)
                    break_now = dy > 3.0 * y_span or (
                        dy > 1.5 * y_span
                        and (prev_y < y_min or prev_y > y_max or yf < y_min or yf > y_max or (prev_y - y_mid) * (yf - y_mid) < 0)
                    )
            if break_now:
                if len(cur) >= 2:
                    segs.append(cur)
                cur = []
            cur.append([xf, yf])
            prev_y = yf
        if len(cur) >= 2:
            segs.append(cur)
        series_out.append({"label": plbl, "latex": ltex, "segments": segs})

    if not any(len(s["segments"]) > 0 for s in series_out):
        return None
    return {
        "xLabel": x_label,
        "xLatex": x_latex,
        "yLabel": "",
        "yLatex": "",
        "parameterLabel": "",
        "parameterLatex": "",
        "logX": bool(log_x),
        "logY": bool(log_y),
        "xMin": float(lo),
        "xMax": float(hi),
        "yMin": float(y_min),
        "yMax": float(y_max),
        "series": series_out,
    }


def _build_parametric_series_data(
    ts: np.ndarray,
    xs: np.ndarray,
    ys: np.ndarray,
    x_label: str,
    x_latex: str,
    y_label: str,
    y_latex: str,
    t_label: str,
    t_latex: str,
) -> Optional[Dict[str, Any]]:
    x_arr = np.asarray(xs, dtype=np.float64)
    y_arr = np.asarray(ys, dtype=np.float64)
    t_arr = np.asarray(ts, dtype=np.float64)
    valid = np.isfinite(x_arr) & np.isfinite(y_arr) & np.isfinite(t_arr) & (np.abs(x_arr) < 1e100) & (np.abs(y_arr) < 1e100)
    if int(np.sum(valid)) < 2:
        return None
    lo_x, hi_x = float(np.min(x_arr[valid])), float(np.max(x_arr[valid]))
    lo_y, hi_y = float(np.min(y_arr[valid])), float(np.max(y_arr[valid]))
    pad_x = max(abs(lo_x) * 0.1, 1.0) if hi_x <= lo_x else 0.05 * (hi_x - lo_x)
    pad_y = max(abs(lo_y) * 0.1, 1.0) if hi_y <= lo_y else 0.05 * (hi_y - lo_y)
    x_min, x_max = lo_x - pad_x, hi_x + pad_x
    y_min, y_max = lo_y - pad_y, hi_y + pad_y
    jump_lim = 2.5 * max(x_max - x_min, y_max - y_min, 1e-12)

    segs: List[List[List[float]]] = []
    cur: List[List[float]] = []
    prev_pt: Optional[Tuple[float, float]] = None
    for x_raw, y_raw, t_raw in zip(x_arr.tolist(), y_arr.tolist(), t_arr.tolist()):
        xf, yf, tf = _safe_float(x_raw), _safe_float(y_raw), _safe_float(t_raw)
        if xf is None or yf is None or tf is None:
            if len(cur) >= 2:
                segs.append(cur)
            cur = []
            prev_pt = None
            continue
        if prev_pt is not None and math.hypot(xf - prev_pt[0], yf - prev_pt[1]) > jump_lim:
            if len(cur) >= 2:
                segs.append(cur)
            cur = []
        cur.append([xf, yf, tf])
        prev_pt = (xf, yf)
    if len(cur) >= 2:
        segs.append(cur)
    if not segs:
        return None
    return {
        "xLabel": x_label,
        "xLatex": x_latex,
        "yLabel": y_label,
        "yLatex": y_latex,
        "parameterLabel": t_label,
        "parameterLatex": t_latex,
        "logX": False,
        "logY": False,
        "xMin": float(x_min),
        "xMax": float(x_max),
        "yMin": float(y_min),
        "yMax": float(y_max),
        "series": [{
            "label": f"{x_label}, {y_label}",
            "latex": f"({x_latex}, {y_latex})",
            "segments": segs,
        }],
    }


def _check_domain_conditions(
    domains_code: Sequence[str],
    rules: Sequence[wl.Rule],
    ctx: wl.WLContext,
) -> List[str]:
    notes: List[str] = []
    for code in domains_code:
        try:
            ast = ctx.normalize_subscript_key(wl.parse_wl(code))
            sub_ast = wl.substitute_ast(ast, rules)
            expr = ctx.to_sympy(sub_ast, evaluate=True)
            if expr is sp.false or expr is False:
                notes.append(f"Not met by the values used: {code}")
        except Exception:
            continue
    return notes


def run_plot(payload: Dict[str, Any], fmt: str = "png") -> Dict[str, Any]:
    defs_code: List[str] = payload.get("definitions", [])
    params_code: List[str] = payload.get("parameters", [])
    domains_code: List[str] = payload.get("domains", [])
    kind: str = payload.get("kind", "line")
    vars_in: List[Dict[str, str]] = payload.get("variables", [])
    curves_in: List[str] = payload.get("curves", [])
    labels_in: List[str] = payload.get("labels", [])
    log_x: bool = bool(payload.get("logX", False)) and kind == "line"
    log_y: bool = bool(payload.get("logY", False)) and kind == "line"

    ctx = wl.WLContext()

    # Parse ASTs first to detect running subscripts
    def_rules: List[wl.Rule] = []
    for code in defs_code:
        r = wl.parse_rule_ast(code)
        if r is not None:
            def_rules.append(r)
    param_rules: List[wl.Rule] = []
    for code in params_code:
        r = wl.parse_rule_ast(code)
        if r is not None:
            param_rules.append(r)
    curve_asts = [wl.parse_wl(c) for c in curves_in]
    var_asts = [(wl.parse_wl(v["name"]), wl.parse_wl(v["from"]), wl.parse_wl(v["to"])) for v in vars_in]

    all_asts: List[Any] = [r.lhs for r in def_rules] + [r.rhs for r in def_rules] + [r.lhs for r in param_rules] + [r.rhs for r in param_rules] + curve_asts
    for n, f, t in var_asts:
        all_asts.extend([n, f, t])
    ctx.register_running_subscripts(all_asts)

    norm_defs = [wl.Rule(ctx.normalize_subscript_key(r.lhs), r.params, ctx.normalize_subscript_key(r.rhs)) for r in def_rules]
    norm_params = [wl.Rule(ctx.normalize_subscript_key(r.lhs), r.params, ctx.normalize_subscript_key(r.rhs)) for r in param_rules]

    var_nodes = [ctx.normalize_subscript_key(n) for n, _, _ in var_asts]
    var_names = {n.name for n in var_nodes if isinstance(n, wl.Sym)}
    if len(var_names) != len(var_nodes):
        return {"error": "A variable to plot over is not a plain name."}

    # Never substitute a plot variable
    filtered_rules = [r for r in (norm_defs + norm_params) if not (isinstance(r.lhs, wl.Sym) and r.lhs.name in var_names)]
    if wl.rules_are_circular(filtered_rules):
        return {"error": "The definitions refer to each other in a circle."}

    # Bounds evaluation
    bounds: List[Tuple[float, float]] = []
    for _, f_ast, t_ast in var_asts:
        f_sub = wl.substitute_ast(ctx.normalize_subscript_key(f_ast), filtered_rules)
        t_sub = wl.substitute_ast(ctx.normalize_subscript_key(t_ast), filtered_rules)
        lo = _eval_scalar_float(ctx.to_sympy(f_sub))
        hi = _eval_scalar_float(ctx.to_sympy(t_sub))
        if lo is None or hi is None or not (lo < hi):
            return {"error": "A range to plot over is not two numbers in order, once the values are put in."}
        bounds.append((lo, hi))

    if log_x and bounds[0][0] <= 0:
        return {"error": "A logarithmic axis needs a range above zero."}

    if not curve_asts:
        return {"error": "There is nothing to plot."}

    var_syms = [ctx.to_sympy(n) for n in var_nodes]
    var_sym_set = set(var_syms)

    # Symbolic display expressions (definitions substituted, constants kept by name)
    shown_tex: List[str] = []
    for c_ast in curve_asts:
        norm_c = ctx.normalize_subscript_key(c_ast)
        sub_c = wl.substitute_ast(norm_c, norm_defs)
        try:
            shown_tex.append(ctx.format_latex(ctx.to_sympy(sub_c, evaluate=True)))
        except Exception:
            shown_tex.append("")

    # Full substitution (definitions + parameter values)
    exprs: List[sp.Expr] = []
    unbound: List[str] = []
    for c_ast in curve_asts:
        norm_c = ctx.normalize_subscript_key(c_ast)
        sub_c = wl.substitute_ast(norm_c, filtered_rules)
        sp_e = ctx.to_sympy(sub_c, evaluate=True)
        if isinstance(sp_e, sp.Equality):
            sp_e = sp_e.lhs - sp_e.rhs
        exprs.append(sp_e)
        for s in sp_e.free_symbols:
            if s not in var_sym_set and s.name not in wl.DOMAIN_NAMES:
                disp = ctx.format_display(s)
                if disp not in unbound:
                    unbound.append(disp)
        for f in sp_e.atoms(sp.core.function.AppliedUndef):
            fname = f.func.__name__
            if fname not in unbound:
                unbound.append(fname)

    if unbound:
        return {
            "error": f"No value could be worked out anywhere in the range. Without a value or a definition: {', '.join(unbound)}."
        }

    notes = _check_domain_conditions(domains_code, filtered_rules, ctx)
    raw_labels = [labels_in[i] if i < len(labels_in) and labels_in[i] else str(i + 1) for i in range(len(exprs))]
    nice_labels = [ctx.format_mathtext_label(lbl) for lbl in raw_labels]
    var_labels = [ctx.format_mathtext_label(v.get("name", "")) for v in vars_in]

    # Sample curves to detect complex values and empty ranges
    if len(var_syms) == 1:
        lo, hi = bounds[0]
        probe_x = np.geomspace(lo, hi, 41) if log_x else np.linspace(lo, hi, 41)
        probe_samples = [_eval_array(e, var_syms, [probe_x]) for e in exprs]
    else:
        x_p = np.linspace(bounds[0][0], bounds[0][1], 11)
        y_p = np.linspace(bounds[1][0], bounds[1][1], 11)
        Xp, Yp = np.meshgrid(x_p, y_p)
        probe_samples = [_eval_array(e, var_syms, [Xp, Yp]) for e in exprs]

    if any(not np.any(np.isfinite(s)) for s in probe_samples):
        return {"error": "No value could be worked out anywhere in the range."}

    is_complex: List[bool] = []
    for s in probe_samples:
        if np.iscomplexobj(s):
            finite = s[np.isfinite(s)]
            is_complex.append(bool(np.any(np.abs(finite.imag) > 1e-9 * (np.abs(finite) + 1e-30))))
        else:
            is_complex.append(False)

    plotted_exprs = list(exprs)
    plotted_labels = list(nice_labels)
    plotted_latex_labels = [_latex_from_mathtext(lbl) for lbl in nice_labels]
    plotted_plain_labels = [_plain_label_from_tex(lbl) for lbl in nice_labels]
    plotted_texts: List[str] = []

    if any(is_complex):
        if kind == "line":
            new_exprs: List[sp.Expr] = []
            new_labels: List[str] = []
            new_latex_labels: List[str] = []
            new_plain_labels: List[str] = []
            new_texts: List[str] = []
            for e, lbl, ltex, plbl, cpx in zip(exprs, nice_labels, plotted_latex_labels, plotted_plain_labels, is_complex):
                raw_t = ctx.format_display(e)
                if cpx:
                    new_exprs.extend([sp.re(e), sp.im(e)])
                    new_labels.extend([f"Re({lbl})", f"Im({lbl})"])
                    new_latex_labels.extend([rf"\operatorname{{Re}}({ltex})", rf"\operatorname{{Im}}({ltex})"])
                    new_plain_labels.extend([f"Re({plbl})", f"Im({plbl})"])
                    new_texts.extend([f"Re[{raw_t}]", f"Im[{raw_t}]"])
                else:
                    new_exprs.append(e)
                    new_labels.append(lbl)
                    new_latex_labels.append(ltex)
                    new_plain_labels.append(plbl)
                    new_texts.append(raw_t)
            plotted_exprs = new_exprs
            plotted_labels = new_labels
            plotted_latex_labels = new_latex_labels
            plotted_plain_labels = new_plain_labels
            plotted_texts = new_texts
            notes.append("The quantity is complex, so its real and imaginary parts are drawn.")
        elif kind in ("surface", "contour", "density"):
            plotted_exprs = [sp.Abs(e) for e in exprs]
            plotted_labels = [f"|{lbl}|" for lbl in nice_labels]
            plotted_latex_labels = [f"|{ltex}|" for ltex in plotted_latex_labels]
            plotted_plain_labels = [f"|{plbl}|" for plbl in plotted_plain_labels]
            plotted_texts = [f"Abs[{ctx.format_display(e)}]" for e in exprs]
            notes.append("The quantity is complex, so its absolute value is drawn.")
        else:
            return {"error": "The quantity is complex, which this kind of plot cannot show."}
    else:
        plotted_texts = [ctx.format_display(e) for e in exprs]

    series_data: Optional[Dict[str, Any]] = None

    # Render figure
    fig = plt.figure(figsize=(6.4, 4.4), facecolor="white")
    try:
        if kind == "line":
            ax = fig.add_subplot(111)
            ax.set_facecolor("white")
            lo, hi = bounds[0]
            xs = np.geomspace(lo, hi, 600) if log_x else np.linspace(lo, hi, 600)
            y_arrays = []
            for e, lbl in zip(plotted_exprs, plotted_labels):
                ys = np.real(_eval_array(e, var_syms, [xs])).astype(np.float64)
                ys[~np.isfinite(ys)] = np.nan
                y_arrays.append(ys)
                ax.plot(xs, ys, linewidth=1.8, label=lbl)
            if fmt != "pdf":
                series_data = _build_line_series_data(
                    xs_base=xs,
                    y_arrays_base=y_arrays,
                    plotted_exprs=plotted_exprs,
                    var_syms=var_syms,
                    plain_labels=plotted_plain_labels,
                    latex_labels=plotted_latex_labels,
                    x_label=_plain_label_from_tex(var_labels[0]),
                    x_latex=_latex_from_mathtext(var_labels[0]),
                    lo=lo,
                    hi=hi,
                    log_x=log_x,
                    log_y=log_y,
                )
            if log_x:
                ax.set_xscale("log")
            if log_y:
                ax.set_yscale("log")
            else:
                ylim = _smart_ylim(y_arrays)
                if ylim is not None:
                    ax.set_ylim(*ylim)
            ax.set_xlabel(var_labels[0])
            ax.grid(True, linestyle=":", alpha=0.5)
            ax.legend(loc="upper center", bbox_to_anchor=(0.5, -0.15), ncol=min(len(plotted_labels), 3), frameon=False)
            fig.tight_layout()

        elif kind == "parametric":
            lo, hi = bounds[0]
            ts = np.linspace(lo, hi, 800)
            coords = [np.real(_eval_array(e, var_syms, [ts])).astype(np.float64) for e in plotted_exprs]
            if len(coords) >= 3:
                ax = fig.add_subplot(111, projection="3d")
                ax.set_facecolor("white")
                ax.plot(coords[0], coords[1], coords[2], linewidth=1.8)
                ax.set_xlabel(plotted_labels[0])
                ax.set_ylabel(plotted_labels[1])
                ax.set_zlabel(plotted_labels[2])
            elif len(coords) == 2:
                ax = fig.add_subplot(111)
                ax.set_facecolor("white")
                ax.plot(coords[0], coords[1], linewidth=1.8)
                ax.set_xlabel(plotted_labels[0])
                ax.set_ylabel(plotted_labels[1])
                ax.grid(True, linestyle=":", alpha=0.5)
                if fmt != "pdf":
                    series_data = _build_parametric_series_data(
                        ts=ts,
                        xs=coords[0],
                        ys=coords[1],
                        x_label=plotted_plain_labels[0],
                        x_latex=plotted_latex_labels[0],
                        y_label=plotted_plain_labels[1],
                        y_latex=plotted_latex_labels[1],
                        t_label=_plain_label_from_tex(var_labels[0]),
                        t_latex=_latex_from_mathtext(var_labels[0]),
                    )
            else:
                return {"error": "A parametric plot needs at least two expressions."}
            fig.tight_layout()

        elif kind == "surface":
            ax = fig.add_subplot(111, projection="3d")
            ax.set_facecolor("white")
            xs = np.linspace(bounds[0][0], bounds[0][1], 90)
            ys = np.linspace(bounds[1][0], bounds[1][1], 90)
            X, Y = np.meshgrid(xs, ys)
            Z = np.real(_eval_array(plotted_exprs[0], var_syms, [X, Y])).astype(np.float64)
            surf = ax.plot_surface(X, Y, Z, cmap="coolwarm", linewidth=0, antialiased=True)
            fig.colorbar(surf, ax=ax, shrink=0.65, pad=0.08)
            ax.set_xlabel(var_labels[0])
            ax.set_ylabel(var_labels[1])
            ax.set_zlabel(plotted_labels[0])
            fig.tight_layout()

        elif kind == "contour":
            ax = fig.add_subplot(111)
            ax.set_facecolor("white")
            xs = np.linspace(bounds[0][0], bounds[0][1], 120)
            ys = np.linspace(bounds[1][0], bounds[1][1], 120)
            X, Y = np.meshgrid(xs, ys)
            Z = np.real(_eval_array(plotted_exprs[0], var_syms, [X, Y])).astype(np.float64)
            cf = ax.contourf(X, Y, Z, levels=15, cmap="coolwarm")
            ax.contour(X, Y, Z, levels=15, colors="k", linewidths=0.4, alpha=0.45)
            fig.colorbar(cf, ax=ax)
            ax.set_xlabel(var_labels[0])
            ax.set_ylabel(var_labels[1])
            ax.set_title(plotted_labels[0])
            fig.tight_layout()

        elif kind == "density":
            ax = fig.add_subplot(111)
            ax.set_facecolor("white")
            xs = np.linspace(bounds[0][0], bounds[0][1], 150)
            ys = np.linspace(bounds[1][0], bounds[1][1], 150)
            X, Y = np.meshgrid(xs, ys)
            Z = np.real(_eval_array(plotted_exprs[0], var_syms, [X, Y])).astype(np.float64)
            pm = ax.pcolormesh(X, Y, Z, cmap="inferno", shading="auto")
            fig.colorbar(pm, ax=ax)
            ax.set_xlabel(var_labels[0])
            ax.set_ylabel(var_labels[1])
            ax.set_title(plotted_labels[0])
            fig.tight_layout()

        elif kind == "vector":
            if len(plotted_exprs) < 2:
                return {"error": "A field needs two components."}
            ax = fig.add_subplot(111)
            ax.set_facecolor("white")
            xs = np.linspace(bounds[0][0], bounds[0][1], 28)
            ys = np.linspace(bounds[1][0], bounds[1][1], 28)
            X, Y = np.meshgrid(xs, ys)
            U = np.real(_eval_array(plotted_exprs[0], var_syms, [X, Y])).astype(np.float64)
            V = np.real(_eval_array(plotted_exprs[1], var_syms, [X, Y])).astype(np.float64)
            speed = np.hypot(U, V)
            ax.streamplot(xs, ys, U, V, color=speed, cmap="viridis", density=1.2)
            ax.set_xlabel(var_labels[0])
            ax.set_ylabel(var_labels[1])
            fig.tight_layout()

        elif kind == "implicit":
            ax = fig.add_subplot(111)
            ax.set_facecolor("white")
            xs = np.linspace(bounds[0][0], bounds[0][1], 180)
            ys = np.linspace(bounds[1][0], bounds[1][1], 180)
            X, Y = np.meshgrid(xs, ys)
            colors = plt.rcParams["axes.prop_cycle"].by_key()["color"]
            handles = []
            for idx, (e, lbl) in enumerate(zip(plotted_exprs, plotted_labels)):
                Z = np.real(_eval_array(e, var_syms, [X, Y])).astype(np.float64)
                c = colors[idx % len(colors)]
                ax.contour(X, Y, Z, levels=[0], colors=[c], linewidths=1.8)
                handles.append(plt.Line2D([0], [0], color=c, lw=1.8, label=lbl))
            ax.set_xlabel(var_labels[0])
            ax.set_ylabel(var_labels[1])
            ax.grid(True, linestyle=":", alpha=0.5)
            ax.legend(handles=handles, loc="upper center", bbox_to_anchor=(0.5, -0.15), ncol=min(len(handles), 3), frameon=False)
            fig.tight_layout()

        else:
            return {"error": "Unknown kind of plot."}

        buf = io.BytesIO()
        if fmt == "pdf":
            fig.savefig(buf, format="pdf", facecolor="white", bbox_inches="tight")
            key = "pdf"
        else:
            fig.savefig(buf, format="png", dpi=150, facecolor="white", bbox_inches="tight")
            key = "png"
        encoded = base64.b64encode(buf.getvalue()).decode("ascii")
        standalone = _build_standalone_plot_script(
            ctx=ctx,
            kind=kind,
            norm_defs=norm_defs,
            norm_params=norm_params,
            var_nodes=var_nodes,
            bounds=bounds,
            curve_asts=[ctx.normalize_subscript_key(c) for c in curve_asts],
            raw_labels=raw_labels,
            var_labels=var_labels,
            is_complex=is_complex,
            log_x=log_x,
            log_y=log_y,
        )
        result_payload: Dict[str, Any] = {
            key: encoded,
            "notes": notes,
            "plotted": plotted_texts,
            "tex": shown_tex,
            "standaloneScript": standalone,
        }
        if fmt != "pdf" and series_data is not None:
            result_payload["seriesData"] = series_data
        return result_payload
    finally:
        plt.close(fig)


def _build_standalone_plot_script(
    ctx: wl.WLContext,
    kind: str,
    norm_defs: Sequence[wl.Rule],
    norm_params: Sequence[wl.Rule],
    var_nodes: Sequence[Any],
    bounds: Sequence[Tuple[float, float]],
    curve_asts: Sequence[Any],
    raw_labels: Sequence[str],
    var_labels: Sequence[str],
    is_complex: Sequence[bool],
    log_x: bool,
    log_y: bool,
) -> str:
    """Emit a self-contained runnable Python script using only SymPy, NumPy, and Matplotlib."""
    builder = wl.PyCodeBuilder(ctx)
    for n in var_nodes:
        if isinstance(n, wl.Sym):
            builder.register_user_name(n.name)
    for r in list(norm_defs) + list(norm_params):
        if isinstance(r.lhs, wl.Sym):
            builder.register_user_name(r.lhs.name, is_function=bool(r.params))

    lines: List[str] = []
    # Declare plot variables
    var_py_names = [builder.register_user_name(n.name) for n in var_nodes]
    sym_fn = builder.use_sympy("symbols")
    lines.append(f"{', '.join(var_py_names)} = {sym_fn}('{' '.join(var_py_names)}', real=True)")

    # Emit parameter values & definitions in topological order
    lines.extend(wl.emit_rule_definitions(list(norm_params) + list(norm_defs), ctx, builder))
    lines.append("")

    # Build curve expressions
    curve_vars: List[str] = []
    for idx, c_ast in enumerate(curve_asts):
        c_py = builder.emit_expr(c_ast)
        cname = f"expr_{idx + 1}"
        lines.append(f"{cname} = {c_py}")
        curve_vars.append(cname)

    lamb_fn = builder.use_sympy("lambdify")
    v_tuple = var_py_names[0] if len(var_py_names) == 1 else f"({', '.join(var_py_names)})"
    lines.append("")

    if kind == "line":
        lo, hi = bounds[0]
        if log_x:
            lines.append(f"xs = np.geomspace({lo:.6g}, {hi:.6g}, 600)")
        else:
            lines.append(f"xs = np.linspace({lo:.6g}, {hi:.6g}, 600)")
        lines.append("plt.figure(figsize=(6.4, 4.4))")
        for cname, lbl, cpx in zip(curve_vars, raw_labels, is_complex):
            nice_lbl = ctx.format_mathtext_label(lbl)
            lines.append(f"f = {lamb_fn}({v_tuple}, {cname}, 'numpy')")
            lines.append("ys = f(xs)")
            if cpx:
                lines.append(f"plt.plot(xs, np.real(ys), label={('Re(' + nice_lbl + ')')!r})")
                lines.append(f"plt.plot(xs, np.imag(ys), label={('Im(' + nice_lbl + ')')!r})")
            else:
                lines.append(f"plt.plot(xs, np.real(ys), label={nice_lbl!r})")
        if log_x:
            lines.append("plt.xscale('log')")
        if log_y:
            lines.append("plt.yscale('log')")
        lines.append(f"plt.xlabel({var_labels[0]!r})")
        lines.append("plt.grid(True, linestyle=':', alpha=0.5)")
        lines.append("plt.legend()")

    elif kind == "parametric":
        lo, hi = bounds[0]
        lines.append(f"ts = np.linspace({lo:.6g}, {hi:.6g}, 800)")
        coords = []
        for idx, cname in enumerate(curve_vars):
            lines.append(f"c{idx + 1} = np.real({lamb_fn}({v_tuple}, {cname}, 'numpy')(ts))")
            coords.append(f"c{idx + 1}")
        if len(coords) >= 3:
            lines.append("ax = plt.figure(figsize=(6.4, 4.4)).add_subplot(111, projection='3d')")
            lines.append(f"ax.plot({', '.join(coords[:3])})")
        else:
            lines.append("plt.figure(figsize=(6.4, 4.4))")
            lines.append(f"plt.plot({', '.join(coords[:2])})")
            lines.append("plt.grid(True, linestyle=':', alpha=0.5)")

    elif kind == "surface":
        lines.append(f"xs = np.linspace({bounds[0][0]:.6g}, {bounds[0][1]:.6g}, 90)")
        lines.append(f"ys = np.linspace({bounds[1][0]:.6g}, {bounds[1][1]:.6g}, 90)")
        lines.append("X, Y = np.meshgrid(xs, ys)")
        expr_arg = f"{builder.use_sympy('Abs')}({curve_vars[0]})" if is_complex[0] else curve_vars[0]
        lines.append(f"Z = np.real({lamb_fn}({v_tuple}, {expr_arg}, 'numpy')(X, Y))")
        lines.append("ax = plt.figure(figsize=(6.4, 4.4)).add_subplot(111, projection='3d')")
        lines.append("ax.plot_surface(X, Y, Z, cmap='coolwarm', linewidth=0)")
        lines.append(f"ax.set_xlabel({var_labels[0]!r}); ax.set_ylabel({var_labels[1]!r})")

    elif kind == "contour":
        lines.append(f"xs = np.linspace({bounds[0][0]:.6g}, {bounds[0][1]:.6g}, 120)")
        lines.append(f"ys = np.linspace({bounds[1][0]:.6g}, {bounds[1][1]:.6g}, 120)")
        lines.append("X, Y = np.meshgrid(xs, ys)")
        expr_arg = f"{builder.use_sympy('Abs')}({curve_vars[0]})" if is_complex[0] else curve_vars[0]
        lines.append(f"Z = np.real({lamb_fn}({v_tuple}, {expr_arg}, 'numpy')(X, Y))")
        lines.append("plt.figure(figsize=(6.4, 4.4))")
        lines.append("plt.contourf(X, Y, Z, levels=15, cmap='coolwarm')")
        lines.append("plt.colorbar()")
        lines.append(f"plt.xlabel({var_labels[0]!r}); plt.ylabel({var_labels[1]!r})")

    elif kind == "density":
        lines.append(f"xs = np.linspace({bounds[0][0]:.6g}, {bounds[0][1]:.6g}, 150)")
        lines.append(f"ys = np.linspace({bounds[1][0]:.6g}, {bounds[1][1]:.6g}, 150)")
        lines.append("X, Y = np.meshgrid(xs, ys)")
        expr_arg = f"{builder.use_sympy('Abs')}({curve_vars[0]})" if is_complex[0] else curve_vars[0]
        lines.append(f"Z = np.real({lamb_fn}({v_tuple}, {expr_arg}, 'numpy')(X, Y))")
        lines.append("plt.figure(figsize=(6.4, 4.4))")
        lines.append("plt.pcolormesh(X, Y, Z, cmap='inferno', shading='auto')")
        lines.append("plt.colorbar()")
        lines.append(f"plt.xlabel({var_labels[0]!r}); plt.ylabel({var_labels[1]!r})")

    elif kind == "vector":
        lines.append(f"xs = np.linspace({bounds[0][0]:.6g}, {bounds[0][1]:.6g}, 28)")
        lines.append(f"ys = np.linspace({bounds[1][0]:.6g}, {bounds[1][1]:.6g}, 28)")
        lines.append("X, Y = np.meshgrid(xs, ys)")
        lines.append(f"U = np.real({lamb_fn}({v_tuple}, {curve_vars[0]}, 'numpy')(X, Y))")
        lines.append(f"V = np.real({lamb_fn}({v_tuple}, {curve_vars[1]}, 'numpy')(X, Y))")
        lines.append("plt.figure(figsize=(6.4, 4.4))")
        lines.append("plt.streamplot(xs, ys, U, V, color=np.hypot(U, V), cmap='viridis')")
        lines.append(f"plt.xlabel({var_labels[0]!r}); plt.ylabel({var_labels[1]!r})")

    elif kind == "implicit":
        lines.append(f"xs = np.linspace({bounds[0][0]:.6g}, {bounds[0][1]:.6g}, 180)")
        lines.append(f"ys = np.linspace({bounds[1][0]:.6g}, {bounds[1][1]:.6g}, 180)")
        lines.append("X, Y = np.meshgrid(xs, ys)")
        lines.append("plt.figure(figsize=(6.4, 4.4))")
        for cname in curve_vars:
            lines.append(f"Z = np.real({lamb_fn}({v_tuple}, {cname}, 'numpy')(X, Y))")
            lines.append("plt.contour(X, Y, Z, levels=[0])")
        lines.append(f"plt.xlabel({var_labels[0]!r}); plt.ylabel({var_labels[1]!r})")
        lines.append("plt.grid(True, linestyle=':', alpha=0.5)")

    lines.append("plt.tight_layout()")
    lines.append("plt.show()")

    header = builder.emit_imports(extra_lines=["import numpy as np", "import matplotlib.pyplot as plt"])
    return header + "\n\n" + "\n".join(lines)
