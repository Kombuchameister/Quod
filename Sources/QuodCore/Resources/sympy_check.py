"""SymPy-based mathematical verification engine mirroring check.wl's JSON contract."""
from __future__ import annotations

import cmath
import functools
import itertools
import math
import operator
import random
import re
import signal
import time
from typing import Any, Dict, Iterable, List, Optional, Sequence, Set, Tuple

import mpmath
import sympy as sp

try:
    import numpy as np
except Exception:  # pragma: no cover
    np = None  # type: ignore[assignment]

import sympy_examples as examples
import wl_to_sympy as wl


# === Matrix & Non-Commuting Operator Verification Helpers ===

_MAT_PRED_MAP: Dict[str, str] = {
    "HermitianMatrixQ": "hermitian",
    "AntihermitianMatrixQ": "antihermitian",
    "SymmetricMatrixQ": "symmetric",
    "AntisymmetricMatrixQ": "antisymmetric",
    "UnitaryMatrixQ": "unitary",
    "OrthogonalMatrixQ": "orthogonal",
    "PositiveDefiniteMatrixQ": "pd",
    "PositiveSemidefiniteMatrixQ": "psd",
    "DiagonalMatrixQ": "diagonal",
    "NormalMatrixQ": "normal",
    "InvertibleMatrixQ": "invertible",
}

_MAT_HEADS: Set[str] = {
    "Dot", "Transpose", "ConjugateTranspose", "Inverse", "PseudoInverse",
    "Tr", "Det", "MatrixExp", "MatrixLog", "MatrixPower", "KroneckerProduct",
    "Eigenvalues", "IdentityMatrix", "DiagonalMatrix",
}

_NC_HEADS: Set[str] = {"NonCommutativeMultiply", "Commutator", "Anticommutator"}

_ALL_MAT_OP_HEADS: Set[str] = _MAT_HEADS | _NC_HEADS | {"Matrices", "Vectors"} | set(_MAT_PRED_MAP.keys())


def _np_expm(A: Any) -> Any:
    """Higham (2005) scaling-and-squaring Pade(13) matrix exponential in pure NumPy."""
    M = np.asarray(A, dtype=np.complex128)
    n = M.shape[0]
    if M.shape != (n, n):
        raise ValueError("MatrixExp requires a square matrix")
    if n == 0:
        return M.copy()
    norm1 = float(np.linalg.norm(M, 1))
    if not math.isfinite(norm1):
        raise ValueError("Non-finite matrix norm")
    b = (
        64764752532480000.0, 32382376266240000.0, 7771770303897600.0,
        1187353796428800.0, 129060195264000.0, 10559470521600.0,
        670442572800.0, 33522128640.0, 1323241920.0, 40840800.0,
        960960.0, 16380.0, 182.0, 1.0,
    )
    theta_13 = 5.371920351148152
    s = 0
    if norm1 > theta_13:
        s = max(0, int(math.ceil(math.log2(norm1 / theta_13))))
        if s > 40:
            raise ValueError("Matrix norm too large for expm")
        M = M / float(1 << s)
    I = np.eye(n, dtype=np.complex128)
    A2 = M @ M
    A4 = A2 @ A2
    A6 = A4 @ A2
    U = M @ (A6 @ (b[13] * A6 + b[11] * A4 + b[9] * A2) + b[7] * A6 + b[5] * A4 + b[3] * A2 + b[1] * I)
    V = A6 @ (b[12] * A6 + b[10] * A4 + b[8] * A2) + b[6] * A6 + b[4] * A4 + b[2] * A2 + b[0] * I
    R = np.linalg.solve(V - U, V + U)
    for _ in range(s):
        R = R @ R
    return R


def _ast_has_head(ast: Any, heads: Set[str]) -> bool:
    if isinstance(ast, wl.Call):
        if isinstance(ast.head, wl.Sym) and ast.head.name in heads:
            return True
        if _ast_has_head(ast.head, heads):
            return True
        return any(_ast_has_head(a, heads) for a in ast.args)
    if isinstance(ast, wl.Lst):
        return any(_ast_has_head(x, heads) for x in ast.items)
    return False


def _ast_declared_mat_vec_syms(asts: Sequence[Any]) -> Set[str]:
    out: Set[str] = set()

    def add_lhs(node: Any) -> None:
        if isinstance(node, wl.Sym) and node.name not in wl.DOMAIN_NAMES:
            out.add(node.name)
        elif isinstance(node, wl.Lst):
            for x in node.items:
                add_lhs(x)
        elif isinstance(node, wl.Call) and isinstance(node.head, wl.Sym) and node.head.name == "Alternatives":
            for x in node.args:
                add_lhs(x)

    for a in asts:
        if isinstance(a, wl.Call) and isinstance(a.head, wl.Sym):
            if a.head.name == "Element" and len(a.args) == 2 and isinstance(a.args[1], wl.Call):
                if isinstance(a.args[1].head, wl.Sym) and a.args[1].head.name in ("Matrices", "Vectors"):
                    add_lhs(a.args[0])
            elif a.head.name in _MAT_PRED_MAP and len(a.args) == 1:
                add_lhs(a.args[0])
    return out


def _ast_is_mat_or_op(ast: Any, declared_syms: Set[str]) -> bool:
    if _ast_has_head(ast, _ALL_MAT_OP_HEADS):
        return True
    if declared_syms:
        def has_sym(n: Any) -> bool:
            if isinstance(n, wl.Sym):
                return n.name in declared_syms
            if isinstance(n, wl.Call):
                return has_sym(n.head) or any(has_sym(x) for x in n.args)
            if isinstance(n, wl.Lst):
                return any(has_sym(x) for x in n.items)
            return False
        return has_sym(ast)
    return False


def _check_mat_assum_clash(mat_asts: Sequence[Any]) -> bool:
    props: Dict[str, Set[str]] = {}
    det_zero: Set[str] = set()

    def add_prop(sym: str, prop: str) -> None:
        props.setdefault(sym, set()).add(prop)

    def lhs_syms(node: Any) -> List[str]:
        if isinstance(node, wl.Sym) and node.name not in wl.DOMAIN_NAMES:
            return [node.name]
        if isinstance(node, wl.Lst):
            res: List[str] = []
            for x in node.items:
                res.extend(lhs_syms(x))
            return res
        if isinstance(node, wl.Call) and isinstance(node.head, wl.Sym) and node.head.name == "Alternatives":
            res = []
            for x in node.args:
                res.extend(lhs_syms(x))
            return res
        return []

    for a in mat_asts:
        if not isinstance(a, wl.Call) or not isinstance(a.head, wl.Sym):
            continue
        h = a.head.name
        if h in _MAT_PRED_MAP and len(a.args) == 1 and isinstance(a.args[0], wl.Sym):
            add_prop(a.args[0].name, _MAT_PRED_MAP[h])
        elif h == "Element" and len(a.args) == 2 and isinstance(a.args[1], wl.Call) and isinstance(a.args[1].head, wl.Sym) and a.args[1].head.name == "Matrices":
            spec = a.args[1].args
            syms = lhs_syms(a.args[0])
            if len(spec) >= 3 and isinstance(spec[2], wl.Call) and isinstance(spec[2].head, wl.Sym):
                tag = spec[2].head.name.lower()
                if tag in ("symmetric", "antisymmetric", "hermitian"):
                    for s in syms:
                        add_prop(s, tag)
        elif h == "Equal" and len(a.args) == 2:
            l, r = a.args
            if isinstance(l, wl.Call) and isinstance(l.head, wl.Sym) and l.head.name == "Det" and len(l.args) == 1 and isinstance(l.args[0], wl.Sym):
                if isinstance(r, wl.Num) and r.raw in ("0", "0.0"):
                    det_zero.add(l.args[0].name)
            elif isinstance(l, wl.Call) and isinstance(l.head, wl.Sym) and l.head.name == "ConjugateTranspose" and len(l.args) == 1 and l.args[0] == r and isinstance(r, wl.Sym):
                add_prop(r.name, "hermitian")
            elif isinstance(l, wl.Call) and isinstance(l.head, wl.Sym) and l.head.name == "Transpose" and len(l.args) == 1 and l.args[0] == r and isinstance(r, wl.Sym):
                add_prop(r.name, "symmetric")
            elif isinstance(l, wl.Call) and isinstance(l.head, wl.Sym) and l.head.name == "ConjugateTranspose" and len(l.args) == 1 and isinstance(l.args[0], wl.Sym):
                if isinstance(r, wl.Call) and isinstance(r.head, wl.Sym) and r.head.name == "Times" and len(r.args) == 2 and isinstance(r.args[0], wl.Num) and r.args[0].raw == "-1" and r.args[1] == l.args[0]:
                    add_prop(l.args[0].name, "antihermitian")
            elif isinstance(l, wl.Call) and isinstance(l.head, wl.Sym) and l.head.name == "Transpose" and len(l.args) == 1 and isinstance(l.args[0], wl.Sym):
                if isinstance(r, wl.Call) and isinstance(r.head, wl.Sym) and r.head.name == "Times" and len(r.args) == 2 and isinstance(r.args[0], wl.Num) and r.args[0].raw == "-1" and r.args[1] == l.args[0]:
                    add_prop(l.args[0].name, "antisymmetric")
        elif h == "Unequal" and len(a.args) == 2:
            l, r = a.args
            if isinstance(l, wl.Call) and isinstance(l.head, wl.Sym) and l.head.name == "Det" and len(l.args) == 1 and isinstance(l.args[0], wl.Sym):
                if isinstance(r, wl.Num) and r.raw in ("0", "0.0"):
                    add_prop(l.args[0].name, "invertible")

    non_sing = {"invertible", "pd", "unitary", "orthogonal"}
    for s, ps in props.items():
        if "pd" in ps and ("antihermitian" in ps or "antisymmetric" in ps):
            return True
        if "hermitian" in ps and "antihermitian" in ps and (ps & non_sing):
            return True
        if "symmetric" in ps and "antisymmetric" in ps and (ps & non_sing):
            return True
        if s in det_zero and (ps & non_sing):
            return True
    return False


def _ast_has_abstract_matrix(ast: Any, declared_syms: Set[str]) -> bool:
    if _ast_has_head(ast, set(_MAT_PRED_MAP.keys())):
        return True
    if declared_syms:
        def mentions(n: Any) -> bool:
            if isinstance(n, wl.Sym):
                return n.name in declared_syms
            if isinstance(n, wl.Call):
                return mentions(n.head) or any(mentions(x) for x in n.args)
            if isinstance(n, wl.Lst):
                return any(mentions(x) for x in n.items)
            return False
        if mentions(ast):
            return True

    def scan(n: Any) -> bool:
        if isinstance(n, wl.Call) and isinstance(n.head, wl.Sym):
            h = n.head.name
            if h == "IdentityMatrix" and len(n.args) == 1 and isinstance(n.args[0], wl.Sym) and n.args[0].name not in wl.DOMAIN_NAMES:
                return True
            if h in _MAT_HEADS:
                for a in n.args:
                    if isinstance(a, wl.Sym) and a.name not in wl.DOMAIN_NAMES:
                        return True
                    if isinstance(a, wl.Call) and isinstance(a.head, wl.Sym) and a.head.name in ("Plus", "Times") and _ast_has_head(a, {"Dot", "Transpose", "ConjugateTranspose", "Inverse", "MatrixExp"}):
                        return True
                    if scan(a):
                        return True
                return False
            return any(scan(a) for a in n.args)
        if isinstance(n, wl.Lst):
            return any(scan(x) for x in n.items)
        return False

    return scan(ast)


def _expand_cc_ast(ast: Any) -> Any:
    """Recursively expand Commutator[a,b] -> a**b - b**a and Anticommutator[a,b] -> a**b + b**a."""
    if isinstance(ast, wl.Call):
        if isinstance(ast.head, wl.Sym) and ast.head.name == "Commutator" and len(ast.args) == 2:
            a = _expand_cc_ast(ast.args[0])
            b = _expand_cc_ast(ast.args[1])
            return wl.Call(wl.Sym("Plus"), (
                wl.Call(wl.Sym("NonCommutativeMultiply"), (a, b)),
                wl.Call(wl.Sym("Times"), (wl.Num("-1"), wl.Call(wl.Sym("NonCommutativeMultiply"), (b, a)))),
            ))
        if isinstance(ast.head, wl.Sym) and ast.head.name == "Anticommutator" and len(ast.args) == 2:
            a = _expand_cc_ast(ast.args[0])
            b = _expand_cc_ast(ast.args[1])
            return wl.Call(wl.Sym("Plus"), (
                wl.Call(wl.Sym("NonCommutativeMultiply"), (a, b)),
                wl.Call(wl.Sym("NonCommutativeMultiply"), (b, a)),
            ))
        return wl.Call(_expand_cc_ast(ast.head), tuple(_expand_cc_ast(a) for a in ast.args))
    if isinstance(ast, wl.Lst):
        return wl.Lst(tuple(_expand_cc_ast(x) for x in ast.items))
    return ast


def _check_noncommutative_step(
    lhs_ast: Optional[Any],
    rhs_ast: Optional[Any],
    is_equation: bool,
    mat_assum_asts: Sequence[Any],
    scalar_assum_parts: Sequence[Any],
    assump_map: Dict[str, Dict[str, Any]],
    ctx: wl.WLContext,
    rng: random.Random,
    deadline: float,
    assum_state: str,
    make_answer: Any,
) -> Dict[str, Any]:
    """Engine A: Symbolic non-commuting operator algebra + truncated Fock-space check."""
    if not is_equation or lhs_ast is None or rhs_ast is None:
        return make_answer("INCONCLUSIVE")
    if lhs_ast == rhs_ast:
        return make_answer("SAME_TEXT")

    lhs_raw = _expand_cc_ast(lhs_ast)
    rhs_raw = _expand_cc_ast(rhs_ast)
    assums_cc = [_expand_cc_ast(a) for a in mat_assum_asts]

    scalar_names: Set[str] = set()
    for p in scalar_assum_parts:
        for s in getattr(p, "free_symbols", ()):
            scalar_names.add(s.name)

    def collect_conj_scalars(n: Any) -> None:
        if isinstance(n, wl.Call):
            if isinstance(n.head, wl.Sym) and n.head.name == "Conjugate" and len(n.args) == 1 and isinstance(n.args[0], wl.Sym):
                scalar_names.add(n.args[0].name)
            for a in n.args:
                collect_conj_scalars(a)
        elif isinstance(n, wl.Lst):
            for x in n.items:
                collect_conj_scalars(x)

    for ast in [lhs_raw, rhs_raw] + assums_cc:
        collect_conj_scalars(ast)

    # Identify operator atoms
    op_atoms: Set[str] = set()

    def collect_ops(n: Any) -> None:
        if isinstance(n, wl.Call) and isinstance(n.head, wl.Sym):
            if n.head.name == "NonCommutativeMultiply":
                for f in n.args:
                    if isinstance(f, wl.Sym) and f.name not in wl.DOMAIN_NAMES and f.name not in scalar_names:
                        op_atoms.add(f.name)
                    elif isinstance(f, wl.Call) and isinstance(f.head, wl.Sym):
                        if f.head.name == "Power" and len(f.args) == 2 and isinstance(f.args[0], wl.Sym) and f.args[0].name not in scalar_names:
                            op_atoms.add(f.args[0].name)
                        elif f.head.name in ("ConjugateTranspose", "Transpose") and len(f.args) == 1 and isinstance(f.args[0], wl.Sym):
                            op_atoms.add(f.args[0].name)
                        else:
                            collect_ops(f)
            elif n.head.name in ("ConjugateTranspose", "Transpose") and len(n.args) == 1 and isinstance(n.args[0], wl.Sym):
                if n.args[0].name not in scalar_names:
                    op_atoms.add(n.args[0].name)
            else:
                for a in n.args:
                    collect_ops(a)
        elif isinstance(n, wl.Lst):
            for x in n.items:
                collect_ops(x)

    for ast in [lhs_raw, rhs_raw] + assums_cc:
        collect_ops(ast)

    # Capture single-symbol operators on RHS of Lie product rules (e.g. sx ** sy == I sz), NOT commutators like [x, p] == I hbar
    for a in assums_cc:
        if isinstance(a, wl.Call) and isinstance(a.head, wl.Sym) and a.head.name == "Equal" and len(a.args) == 2:
            if isinstance(a.args[0], wl.Call) and isinstance(a.args[0].head, wl.Sym) and a.args[0].head.name == "NonCommutativeMultiply":
                cands: List[str] = []
                def find_cands(n: Any) -> None:
                    if isinstance(n, wl.Sym) and n.name not in wl.DOMAIN_NAMES and n.name not in scalar_names and n.name not in ("I", "E", "Pi"):
                        cands.append(n.name)
                    elif isinstance(n, wl.Call):
                        for x in n.args:
                            find_cands(x)
                find_cands(a.args[1])
                if len(set(cands)) == 1:
                    op_atoms.add(cands[0])

    op_atoms -= scalar_names

    # Operator atom tuple representation: (base_name, adj_tag) where adj_tag in ("", "H", "T")
    OpAtom = Tuple[str, str]
    Word = Tuple[OpAtom, ...]
    NF = Dict[Word, sp.Expr]

    def op_key(atom: OpAtom) -> Tuple[str, int]:
        name, tag = atom
        disp = _ident_display_name(name)
        return (disp, 0 if tag in ("H", "T") else 1)

    def op_less(a: OpAtom, b: OpAtom) -> bool:
        return op_key(a) < op_key(b)

    def is_op_ast(n: Any) -> bool:
        if isinstance(n, wl.Sym):
            return n.name in op_atoms
        if isinstance(n, wl.Call) and isinstance(n.head, wl.Sym):
            if n.head.name in ("NonCommutativeMultiply", "Commutator", "Anticommutator"):
                return True
            if n.head.name in ("ConjugateTranspose", "Transpose") and len(n.args) == 1:
                return is_op_ast(n.args[0])
            return any(is_op_ast(a) for a in n.args)
        if isinstance(n, wl.Lst):
            return any(is_op_ast(x) for x in n.items)
        return False

    def add_term(nf: NF, word: Word, coeff: Any) -> None:
        c = sp.sympify(coeff)
        if c == 0:
            return
        if word in nf:
            s = nf[word] + c
            if s == 0:
                del nf[word]
            else:
                nf[word] = s
        else:
            nf[word] = c

    def mul_nf(a: NF, b: NF) -> NF:
        res: NF = {}
        for wa, ca in a.items():
            for wb, cb in b.items():
                add_term(res, wa + wb, ca * cb)
        return res

    def pow_nf(a: NF, k: int) -> Optional[NF]:
        if k == 0:
            return {(): sp.Integer(1)}
        if k == 1:
            return dict(a)
        if 0 <= k <= 12:
            res = dict(a)
            for _ in range(k - 1):
                res = mul_nf(res, a)
            return res
        return None

    adj_rules: Dict[OpAtom, Tuple[int, OpAtom]] = {}  # e.g. (H, "H") -> (1, (H, ""))

    def apply_adj(word: Word, tag: str) -> Tuple[int, Word]:
        sign = 1
        out: List[OpAtom] = []
        for name, cur_tag in reversed(word):
            if cur_tag == tag:
                atom = (name, "")
            elif tag == "H" and cur_tag == "T":
                atom = (name, "HT")
            else:
                atom = (name, tag)
            if atom in adj_rules:
                s_mul, repl = adj_rules[atom]
                sign *= s_mul
                out.append(repl)
            else:
                out.append(atom)
        return sign, tuple(out)

    def nc_expand(n: Any) -> Optional[NF]:
        if isinstance(n, wl.Num):
            val = ctx._parse_number(n)
            return {} if val == 0 else {(): val}
        if not is_op_ast(n):
            try:
                val = ctx.to_sympy(n, evaluate=True)
                return {} if val == 0 else {(): val}
            except Exception:
                return None
        if isinstance(n, wl.Sym) and n.name in op_atoms:
            return {((n.name, ""),): sp.Integer(1)}
        if isinstance(n, wl.Call) and isinstance(n.head, wl.Sym):
            h = n.head.name
            if h in ("ConjugateTranspose", "Transpose") and len(n.args) == 1:
                inner = nc_expand(n.args[0])
                if inner is None:
                    return None
                tag = "H" if h == "ConjugateTranspose" else "T"
                res: NF = {}
                for w, c in inner.items():
                    s_mul, rw = apply_adj(w, tag)
                    nc = sp.conjugate(c) if tag == "H" else c
                    add_term(res, rw, s_mul * nc)
                return res
            if h == "Plus":
                res = {}
                for a in n.args:
                    sub = nc_expand(a)
                    if sub is None:
                        return None
                    for w, c in sub.items():
                        add_term(res, w, c)
                return res
            if h == "Times":
                scalars: List[Any] = []
                ops: List[Any] = []
                for f in n.args:
                    if is_op_ast(f):
                        ops.append(f)
                    else:
                        scalars.append(f)
                sc = sp.Integer(1)
                for s_ast in scalars:
                    try:
                        sc = sc * ctx.to_sympy(s_ast, evaluate=True)
                    except Exception:
                        return None
                if not ops:
                    return {} if sc == 0 else {(): sc}
                res = nc_expand(ops[0])
                if res is None:
                    return None
                for op in ops[1:]:
                    sub = nc_expand(op)
                    if sub is None:
                        return None
                    res = mul_nf(res, sub)
                return {w: sc * c for w, c in res.items() if sc * c != 0}
            if h == "Divide" and len(n.args) == 2 and not is_op_ast(n.args[1]):
                num = nc_expand(n.args[0])
                if num is None:
                    return None
                try:
                    den = ctx.to_sympy(n.args[1], evaluate=True)
                except Exception:
                    return None
                return {w: c / den for w, c in num.items()}
            if h == "NonCommutativeMultiply":
                res = {(): sp.Integer(1)}
                for f in n.args:
                    sub = nc_expand(f)
                    if sub is None:
                        return None
                    res = mul_nf(res, sub)
                return res
            if h in ("Power", "MatrixPower") and len(n.args) == 2:
                try:
                    k_val = ctx.to_sympy(n.args[1], evaluate=True)
                except Exception:
                    return None
                if getattr(k_val, "is_integer", False) and k_val.is_number:
                    k_int = int(k_val)
                    if 0 <= k_int <= 12:
                        base = nc_expand(n.args[0])
                        return None if base is None else pow_nf(base, k_int)
                return None
            if h == "IdentityMatrix":
                return {(): sp.Integer(1)}
        return None

    # Check for MatrixExp / Exp with bosonic CCR -> truncated Fock-space check
    has_exp_op = _ast_has_head(lhs_raw, {"MatrixExp"}) or _ast_has_head(rhs_raw, {"MatrixExp"})
    if not has_exp_op:
        def find_exp_op(n: Any) -> bool:
            if isinstance(n, wl.Call) and isinstance(n.head, wl.Sym) and n.head.name == "Exp" and len(n.args) == 1:
                return is_op_ast(n.args[0])
            if isinstance(n, wl.Call):
                return any(find_exp_op(a) for a in n.args)
            return False
        has_exp_op = find_exp_op(lhs_raw) or find_exp_op(rhs_raw)

    bosonic_pair: Optional[Tuple[str, str]] = None
    if has_exp_op and np is not None:
        for a in assums_cc:
            if isinstance(a, wl.Call) and isinstance(a.head, wl.Sym) and a.head.name == "Equal" and len(a.args) == 2:
                l_nf = nc_expand(a.args[0])
                r_nf = nc_expand(a.args[1])
                if l_nf is None or r_nf is None:
                    continue
                d: NF = {}
                for w, c in l_nf.items():
                    add_term(d, w, c)
                for w, c in r_nf.items():
                    add_term(d, w, -c)
                twos = [w for w in d if len(w) == 2]
                const = d.get((), sp.Integer(0))
                if len(twos) == 2 and twos[0] == tuple(reversed(twos[1])) and d[twos[0]] == -d[twos[1]] and const != 0:
                    w0 = twos[0]
                    if w0[0][0] == w0[1][0]:
                        if w0[0][1] == "" and w0[1][1] == "H" and d[w0] == -const:
                            bosonic_pair = (w0[0][0], w0[0][0])
                        elif w0[0][1] == "H" and w0[1][1] == "" and d[w0] == const:
                            bosonic_pair = (w0[0][0], w0[0][0])

    if has_exp_op and bosonic_pair is not None and np is not None:
        n_dim = 18
        a_mat = np.zeros((n_dim, n_dim), dtype=np.complex128)
        for i in range(n_dim - 1):
            a_mat[i, i + 1] = math.sqrt(i + 1)
        adag_mat = a_mat.conj().T
        id_mat = np.eye(n_dim, dtype=np.complex128)
        op_name = bosonic_pair[0]
        s_vars = [s for s in _free_vars([ctx.to_sympy(lhs_raw, evaluate=False), ctx.to_sympy(rhs_raw, evaluate=False)]) if s.name not in op_atoms]

        def eval_fock(n: Any, svals: Dict[str, complex]) -> Any:
            if isinstance(n, wl.Num):
                return float(ctx._parse_number(n)) * id_mat
            if isinstance(n, wl.Sym):
                if n.name == op_name:
                    return a_mat
                if n.name == "I":
                    return 1j * id_mat
                if n.name == "Pi":
                    return math.pi * id_mat
                if n.name == "E":
                    return math.e * id_mat
                if n.name in svals:
                    return svals[n.name] * id_mat
                return None
            if isinstance(n, wl.Call) and isinstance(n.head, wl.Sym):
                h = n.head.name
                if h == "Conjugate" and len(n.args) == 1:
                    if isinstance(n.args[0], wl.Sym) and n.args[0].name in svals:
                        return complex(svals[n.args[0].name]).conjugate() * id_mat
                if h == "ConjugateTranspose" and len(n.args) == 1:
                    m = eval_fock(n.args[0], svals)
                    return None if m is None else m.conj().T
                if h == "Transpose" and len(n.args) == 1:
                    m = eval_fock(n.args[0], svals)
                    return None if m is None else m.T
                if h == "Plus":
                    acc = np.zeros((n_dim, n_dim), dtype=np.complex128)
                    for a in n.args:
                        m = eval_fock(a, svals)
                        if m is None:
                            return None
                        acc = acc + m
                    return acc
                if h in ("Times", "NonCommutativeMultiply"):
                    acc = id_mat.copy()
                    for a in n.args:
                        m = eval_fock(a, svals)
                        if m is None:
                            return None
                        acc = acc @ m
                    return acc
                if h in ("MatrixExp", "Exp") and len(n.args) == 1:
                    m = eval_fock(n.args[0], svals)
                    return None if m is None else _np_expm(m)
                if h in ("Power", "MatrixPower") and len(n.args) == 2:
                    m = eval_fock(n.args[0], svals)
                    if m is None:
                        return None
                    k_val = int(ctx.to_sympy(n.args[1], evaluate=True))
                    return np.linalg.matrix_power(m, k_val)
            return None

        ok = 0
        for _ in range(4):
            svals: Dict[str, complex] = {}
            for sv in s_vars:
                r = rng.uniform(0.1, 0.35)
                if assump_map.get(sv.name, {}).get("real"):
                    svals[sv.name] = r * rng.choice([-1.0, 1.0])
                else:
                    th = rng.uniform(-math.pi, math.pi)
                    svals[sv.name] = r * complex(math.cos(th), math.sin(th))
            lv = eval_fock(lhs_raw, svals)
            rv = eval_fock(rhs_raw, svals)
            if lv is None or rv is None:
                return make_answer("INCONCLUSIVE")
            sub_l = lv[:4, :4]
            sub_r = rv[:4, :4]
            err = float(np.max(np.abs(sub_l - sub_r)))
            scale = max(1.0, float(np.max(np.abs(sub_l))), float(np.max(np.abs(sub_r))))
            if math.isfinite(err) and err <= 1e-8 * scale:
                ok += 1
            else:
                return make_answer("COUNTEREXAMPLE", {
                    "at": ", ".join(f"{k} = {v:.4g}" for k, v in svals.items()),
                    "leftValue": str(np.round(sub_l[:2, :2], 5).tolist()),
                    "rightValue": str(np.round(sub_r[:2, :2], 5).tolist()),
                })
        # The numbers are drawn whatever the conditions say of them, so they don't cover conditions with several cases.
        covered = _parts_of(scalar_assum_parts, s_vars, [], assump_map, rng, deadline, few=True) is None
        return make_answer("NUMERIC_OK", {"points": ok, "domainKind": "operators", "only": ""}) if ok > 0 and covered else make_answer("INCONCLUSIVE")

    # Extract adjoint rules
    for a in assums_cc:
        if not isinstance(a, wl.Call) or not isinstance(a.head, wl.Sym):
            continue
        h = a.head.name
        if h in _MAT_PRED_MAP and len(a.args) == 1 and isinstance(a.args[0], wl.Sym):
            prop = _MAT_PRED_MAP[h]
            nm = a.args[0].name
            if prop == "hermitian":
                adj_rules[(nm, "H")] = (1, (nm, ""))
            elif prop == "antihermitian":
                adj_rules[(nm, "H")] = (-1, (nm, ""))
            elif prop == "symmetric":
                adj_rules[(nm, "T")] = (1, (nm, ""))
            elif prop == "antisymmetric":
                adj_rules[(nm, "T")] = (-1, (nm, ""))
        elif h == "Equal" and len(a.args) == 2:
            l, r = a.args
            if isinstance(l, wl.Call) and isinstance(l.head, wl.Sym) and l.head.name in ("ConjugateTranspose", "Transpose") and len(l.args) == 1 and isinstance(l.args[0], wl.Sym):
                tag = "H" if l.head.name == "ConjugateTranspose" else "T"
                if r == l.args[0]:
                    adj_rules[(l.args[0].name, tag)] = (1, (l.args[0].name, ""))
            elif isinstance(r, wl.Call) and isinstance(r.head, wl.Sym) and r.head.name in ("ConjugateTranspose", "Transpose") and len(r.args) == 1 and isinstance(r.args[0], wl.Sym):
                tag = "H" if r.head.name == "ConjugateTranspose" else "T"
                if l == r.args[0]:
                    adj_rules[(r.args[0].name, tag)] = (1, (r.args[0].name, ""))

    # Extract oriented binary rewrite rules: quad, prod, bin-swap
    quad_rules: List[Tuple[Word, NF]] = []
    prod_rules: List[Tuple[Word, NF]] = []
    bin_rules: List[Tuple[Word, NF]] = []
    seen_lhs: Set[Word] = set()
    relations: List[NF] = []
    unread: List[Set[str]] = []  # The names in what is said of the operators and can't be used here.

    for a in assums_cc:
        if not isinstance(a, wl.Call) or not isinstance(a.head, wl.Sym) or a.head.name != "Equal" or len(a.args) != 2:
            continue
        l, r = a.args
        if any(isinstance(x, wl.Call) and isinstance(x.head, wl.Sym) and x.head.name in ("ConjugateTranspose", "Transpose") for x in (l, r)):
            if not any(isinstance(x, wl.Call) and x.args == (y,) for x, y in ((l, r), (r, l))):
                unread.append(_names_of(a))
            continue
        l_nf = nc_expand(l)
        r_nf = nc_expand(r)
        if l_nf is None or r_nf is None:
            unread.append(_names_of(a))
            continue
        d: NF = {}
        for w, c in l_nf.items():
            add_term(d, w, c)
        for w, c in r_nf.items():
            add_term(d, w, -c)
        relations.append(d)
    # The adjoint of a relation holds too.
    for d in list(relations):
        turned: NF = {}
        for w, c in d.items():
            sign, back = apply_adj(w, "H")
            add_term(turned, back, sign * sp.conjugate(c))
        if turned != d:
            relations.append(turned)
    for d in relations:
        twos = [w for w in d if len(w) == 2]
        if len(twos) == 1 and all(len(w) <= 1 for w in d if w != twos[0]):
            w = twos[0]
            if w in seen_lhs:
                continue
            seen_lhs.add(w)
            c = d[w]
            rhs_r = {k: -v / c for k, v in d.items() if k != w}
            if w[0] == w[1]:
                quad_rules.append((w, rhs_r))
            else:
                prod_rules.append((w, rhs_r))
        elif len(twos) == 2:
            w1, w2 = twos
            if w1 == tuple(reversed(w2)):
                hi, lo = (w2, w1) if op_less(w1[0], w2[0]) else (w1, w2)
                if hi in seen_lhs:
                    continue
                c_hi = d[hi]
                c_lo = d[lo]
                if c_hi.is_number and c_hi != 0:
                    seen_lhs.add(hi)
                    rhs_r: NF = {lo: -c_lo / c_hi}
                    for k, v in d.items():
                        if k != w1 and k != w2:
                            rhs_r[k] = -v / c_hi
                    bin_rules.append((hi, rhs_r))

    all_rules = quad_rules + prod_rules + bin_rules

    def normalize_nf(expr_nf: NF) -> Optional[NF]:
        if not all_rules:
            return dict(expr_nf)
        cur = dict(expr_nf)
        for _ in range(250):
            if time.monotonic() > deadline:
                return None
            changed = False
            nxt: NF = {}
            for w, coeff in cur.items():
                if coeff == 0:
                    continue
                matched = False
                if len(w) >= 2:
                    for lhs_w, rhs_r in all_rules:
                        for idx in range(len(w) - len(lhs_w) + 1):
                            if w[idx : idx + len(lhs_w)] == lhs_w:
                                pref = w[:idx]
                                suff = w[idx + len(lhs_w) :]
                                for k, rc in rhs_r.items():
                                    add_term(nxt, pref + k + suff, coeff * rc)
                                matched = True
                                changed = True
                                break
                        if matched:
                            break
                if not matched:
                    add_term(nxt, w, coeff)
            cleaned: NF = {}
            for w, c in nxt.items():
                sc = sp.simplify(c)
                if sc != 0:
                    cleaned[w] = sc
            cur = cleaned
            if not changed:
                return cur
            if len(cur) > 400:
                return None
        return cur

    lhs_nf = nc_expand(lhs_raw)
    rhs_nf = nc_expand(rhs_raw)
    if lhs_nf is None or rhs_nf is None:
        return make_answer("INCONCLUSIVE")
    lhs_nf = normalize_nf(lhs_nf)
    rhs_nf = normalize_nf(rhs_nf)
    if lhs_nf is None or rhs_nf is None:
        return make_answer("TIMEOUT")

    diff: NF = {}
    for w, c in lhs_nf.items():
        add_term(diff, w, c)
    for w, c in rhs_nf.items():
        add_term(diff, w, -c)
    final_diff: NF = {}
    for w, c in diff.items():
        sc = sp.simplify(c)
        if sc != 0:
            final_diff[w] = sc

    if not final_diff:
        return make_answer("VERIFIED" if assum_state == "fine" else "UNSURE_ASSUMPTIONS")

    # What is left over shows a difference only where it is a number other than 0: |u|^2 and u times its conjugate are written
    # differently, and |u|^2 + |v|^2 may be said to be 1.
    about = {nm for w in list(lhs_nf) + list(rhs_nf) for nm, _ in w}

    def rank(w: Word) -> Any:
        return len(w), [(op_key(atom), atom[1]) for atom in w]

    def nothing(nf: Optional[NF]) -> bool:
        return nf is not None and all(_zero_under(c, scalar_assum_parts) for c in nf.values())

    def completed() -> bool:
        """Adds what follows from the rules where two of them bear on one product, as x ** z == -I y does from x ** x == 1 and
        x ** y == I z. True once nothing new follows and everything said of these operators is among the rules: then sides that stay
        different are different."""
        if any(names & about for names in unread):
            return False
        waiting = [d for d in relations if any(nm in about for w in d for nm, _ in w)]
        paired = 0
        while waiting or paired < len(all_rules) ** 2:
            if time.monotonic() > deadline or len(all_rules) > 60:
                return False
            if waiting:
                rest = normalize_nf(waiting.pop())
                if nothing(rest):
                    continue
                if rest is None:
                    return False
                lead = max(rest, key=rank)
                # A number that is said to be 0, or a rule that holds only where some symbol is not 0.
                if not lead or not rest[lead].is_number:
                    return False
                all_rules.append((lead, {k: -c / rest[lead] for k, c in rest.items() if k != lead}))
                paired = 0
                continue
            (w1, r1), (w2, r2) = all_rules[paired // len(all_rules)], all_rules[paired % len(all_rules)]
            paired += 1
            if not all(nm in about for nm, _ in w1 + w2):
                continue
            for shared in range(1, min(len(w1), len(w2)) + 1):
                if w1[-shared:] == w2[:shared] and (len(w1), len(w2)) != (shared, shared):
                    pair: NF = {}
                    for k, c in r1.items():
                        add_term(pair, k + w2[shared:], c)
                    for k, c in r2.items():
                        add_term(pair, w1[:-shared] + k, -c)
                    waiting.append(pair)
        return True

    whole = completed()
    final_diff = normalize_nf(final_diff)
    if final_diff is None:
        return make_answer("TIMEOUT")
    if nothing(final_diff):
        return make_answer("VERIFIED" if assum_state == "fine" else "UNSURE_ASSUMPTIONS")
    left_over = list(final_diff.values())
    if not whole:
        return make_answer("INCONCLUSIVE")
    if any(c.free_symbols for c in left_over):
        judged = [p for p in scalar_assum_parts if not _atoms_of(p, sp.core.function.AppliedUndef) or getattr(getattr(p, "func", None), "__name__", "") == "Element"]
        points = _points_on(judged, _free_vars(left_over + judged), assump_map, rng, wanted=6, until=min(deadline, time.monotonic() + 4.0))
        if np is not None and not any(_far_from_zero(c, pt) for pt in points for c in left_over):
            return make_answer("INCONCLUSIVE")

    def format_word(w: Word) -> str:
        if not w:
            return "1"
        parts = []
        for nm, tag in w:
            disp = _ident_display_name(nm)
            if tag == "H":
                parts.append(f"ConjugateTranspose[{disp}]")
            elif tag == "T":
                parts.append(f"Transpose[{disp}]")
            else:
                parts.append(disp)
        return " ** ".join(parts)

    def format_nf(nf: NF) -> str:
        if not nf:
            return "0"
        items = []
        for w in sorted(nf.keys(), key=lambda x: (len(x), [op_key(a) for a in x])):
            c = nf[w]
            ws = format_word(w)
            if not w:
                items.append(ctx.format_display(c))
            elif c == 1:
                items.append(ws)
            elif c == -1:
                items.append(f"-{ws}")
            else:
                items.append(f"({ctx.format_display(c)})*{ws}")
        return " + ".join(items)

    extra: Dict[str, Any] = {
        "usedLeft": format_nf(lhs_nf),
        "usedRight": format_nf(rhs_nf),
    }

    # Constant ratio diagnosis (e.g. sign flip -1 or factor 3/2)
    if rhs_nf and set(lhs_nf.keys()) == set(rhs_nf.keys()):
        ratios = {sp.simplify(lhs_nf[k] / rhs_nf[k]) for k in lhs_nf}
        if len(ratios) == 1:
            r0 = next(iter(ratios))
            if r0.is_number and r0 != 0 and r0 != 1:
                extra["relation"] = "ratio"
                extra["factor"] = ctx.format_display(r0)
                extra["factorTeX"] = ctx.format_latex(r0)

    # Free-algebra missing-commutativity check & 2x2 integer counterexample
    free_alg = not all_rules
    if free_alg and len(op_atoms) >= 2:
        comm_diff: Dict[Tuple[OpAtom, ...], sp.Expr] = {}
        for w, c in final_diff.items():
            sw = tuple(sorted(w, key=op_key))
            comm_diff[sw] = comm_diff.get(sw, sp.Integer(0)) + c
        if all(sp.simplify(v) == 0 for v in comm_diff.values()):
            p1, p2 = sorted(op_atoms)[:2]
            d1, d2 = _ident_display_name(p1), _ident_display_name(p2)
            l1, l2 = _ident_latex_name(p1), _ident_latex_name(p2)
            extra["condition"] = f"{d1} ** {d2} == {d2} ** {d1}"
            extra["conditionTeX"] = rf"{l1} \, {l2} = {l2} \, {l1}"
            extra["conditionProved"] = True

        if np is not None:
            for _ in range(12):
                mats = {nm: np.array([[rng.randint(-2, 2), rng.randint(-2, 2)], [rng.randint(-2, 2), rng.randint(-2, 2)]], dtype=np.complex128) for nm in sorted(op_atoms)}
                def eval_nf_mat(nf: NF) -> Any:
                    acc = np.zeros((2, 2), dtype=np.complex128)
                    for w, c in nf.items():
                        prod = np.eye(2, dtype=np.complex128)
                        for nm, tag in w:
                            m = mats[nm]
                            if tag == "H":
                                m = m.conj().T
                            elif tag == "T":
                                m = m.T
                            prod = prod @ m
                        acc = acc + complex(c.evalf()) * prod
                    return acc
                try:
                    lm = eval_nf_mat(lhs_nf)
                    rm = eval_nf_mat(rhs_nf)
                    if not np.allclose(lm, rm):
                        extra["at"] = ", ".join(f"{_ident_display_name(k)} = {v.real.astype(int).tolist()}" for k, v in list(mats.items())[:3])
                        extra["leftValue"] = str(lm.real.astype(int).tolist())
                        extra["rightValue"] = str(rm.real.astype(int).tolist())
                        return make_answer("COUNTEREXAMPLE", extra)
                except Exception:
                    break

    return make_answer("COUNTEREXAMPLE", extra)


def _ident_display_name(name: str) -> str:
    if name.startswith("WL_"):
        return name[3:]
    m = re.fullmatch(r"cap([A-Z])", name)
    return m.group(1) if m else name


def _ident_latex_name(name: str) -> str:
    return wl._ident_to_latex(name)


def _names_of(node: Any) -> Set[str]:
    """The paper's names in an expression."""
    if isinstance(node, wl.Sym):
        return set() if node.name in wl.DOMAIN_NAMES or node.name in wl.BUILTIN_FUNCS or node.name in ("I", "E", "Pi") else {node.name}
    if isinstance(node, wl.Call):
        return _names_of(node.head).union(*(_names_of(a) for a in node.args))
    if isinstance(node, wl.Lst):
        return set().union(*(_names_of(a) for a in node.items))
    return set()


def _and_parts(node: Any) -> List[Any]:
    if isinstance(node, wl.Call) and node.head == wl.Sym("And"):
        return [part for a in node.args for part in _and_parts(a)]
    return [node]


def _ast_walk(node: Any) -> Iterable[Any]:
    yield node
    for part in wl._parts_of(node):
        yield from _ast_walk(part)


def _plain_tex(node: Any) -> str:
    """An assumption SymPy has no form for, as text."""
    if isinstance(node, wl.Call) and any(isinstance(n, wl.Lst) for n in _ast_walk(node)):
        return rf"\text{{{wl._wl_text(node)}}}"
    if isinstance(node, wl.Call) and node.head == wl.Sym("Distributed") and len(node.args) == 2:
        return rf"{_plain_tex(node.args[0])} \sim {_plain_tex(node.args[1])}"
    if isinstance(node, wl.Call):
        return rf"{_plain_tex(node.head)}({', '.join(_plain_tex(a) for a in node.args)})"
    if isinstance(node, wl.Sym):
        return _ident_latex_name(node.name)
    return str(getattr(node, "raw", ""))


def _check_matrix_step(
    lhs_ast: Optional[Any],
    rhs_ast: Optional[Any],
    claim_ast: Optional[Any],
    is_equation: bool,
    tolerance: Optional[float],
    mat_assum_asts: Sequence[Any],
    scalar_assum_parts: Sequence[Any],
    assump_map: Dict[str, Dict[str, Any]],
    ctx: wl.WLContext,
    rng: random.Random,
    deadline: float,
    assum_state: str,
    make_answer: Any,
    scalar_equations: Sequence[Any] = (),
) -> Dict[str, Any]:
    """Engine B: Symbolic matrix canonicalization + class-aware randomized NumPy testing."""
    if np is None:
        return make_answer("INCONCLUSIVE")

    mat_syms: Set[str] = set()
    vec_syms: Set[str] = set()
    mat_props: Dict[str, Set[str]] = {}
    mat_field: Dict[str, str] = {}
    mat_dims: Dict[str, Tuple[Any, Any]] = {}
    comm_pairs: List[Tuple[str, str]] = []
    dsu: Dict[Any, Any] = {}

    def find_r(x: Any) -> Any:
        while x in dsu and dsu[x] != x:
            x = dsu[x]
        return x

    def unify(a: Any, b: Any) -> bool:
        ra, rb = find_r(a), find_r(b)
        if ra == rb:
            return True
        if isinstance(ra, int) and isinstance(rb, int):
            return False
        # A length given as a letter is never taken to be 1, or much that is false of longer vectors would pass.
        if ra == 1 or rb == 1:
            return False
        if isinstance(ra, int):
            dsu[rb] = ra
        elif isinstance(rb, int):
            dsu[ra] = rb
        else:
            dsu[ra] = rb
        return True

    def add_prop(s: str, p: str) -> None:
        mat_props.setdefault(s, set()).add(p)

    def add_field(s: str, f: str) -> None:
        if s not in mat_field or mat_field[s] == "untyped":
            mat_field[s] = f

    def set_dim(s: str, r: Any, c: Any) -> bool:
        if s not in mat_dims:
            mat_dims[s] = (r, c)
            return True
        return unify(mat_dims[s][0], r) and unify(mat_dims[s][1], c)

    def dim_atom(n: Any) -> Any:
        if isinstance(n, wl.Num):
            return int(float(n.raw))
        if isinstance(n, wl.Sym):
            return n.name
        return str(n)

    def lhs_names(node: Any) -> List[str]:
        if isinstance(node, wl.Sym) and node.name not in wl.DOMAIN_NAMES:
            return [node.name]
        if isinstance(node, wl.Lst):
            res: List[str] = []
            for x in node.items:
                res.extend(lhs_names(x))
            return res
        if isinstance(node, wl.Call) and isinstance(node.head, wl.Sym) and node.head.name == "Alternatives":
            res = []
            for x in node.args:
                res.extend(lhs_names(x))
            return res
        return []

    scalar_sym_names = {s.name for p in scalar_assum_parts for s in getattr(p, "free_symbols", ())}
    shape_ok = True

    for a in mat_assum_asts:
        if not isinstance(a, wl.Call) or not isinstance(a.head, wl.Sym):
            continue
        h = a.head.name
        if h == "Element" and len(a.args) == 2 and isinstance(a.args[1], wl.Call) and isinstance(a.args[1].head, wl.Sym):
            spec_h = a.args[1].head.name
            spec = a.args[1].args
            syms = lhs_names(a.args[0])
            if spec_h == "Matrices":
                dims = spec[0] if spec else None
                fld = "untyped"
                if len(spec) >= 2 and isinstance(spec[1], wl.Sym):
                    fld = "real" if spec[1].name == "Reals" else ("complex" if spec[1].name == "Complexes" else "untyped")
                sym_tag = spec[2].head.name.lower() if len(spec) >= 3 and isinstance(spec[2], wl.Call) and isinstance(spec[2].head, wl.Sym) else None
                for s in syms:
                    mat_syms.add(s)
                    add_field(s, fld)
                    if sym_tag in ("symmetric", "antisymmetric", "hermitian"):
                        add_prop(s, sym_tag)
                    if isinstance(dims, wl.Lst) and len(dims.items) == 2:
                        if not set_dim(s, dim_atom(dims.items[0]), dim_atom(dims.items[1])):
                            shape_ok = False
            elif spec_h == "Vectors":
                dim = spec[0] if spec else None
                fld = "untyped"
                if len(spec) >= 2 and isinstance(spec[1], wl.Sym):
                    fld = "real" if spec[1].name == "Reals" else ("complex" if spec[1].name == "Complexes" else "untyped")
                for s in syms:
                    vec_syms.add(s)
                    add_field(s, fld)
                    if dim is not None:
                        if not set_dim(s, dim_atom(dim), 1):
                            shape_ok = False
        elif h in _MAT_PRED_MAP and len(a.args) == 1 and isinstance(a.args[0], wl.Sym):
            mat_syms.add(a.args[0].name)
            add_prop(a.args[0].name, _MAT_PRED_MAP[h])
        elif h == "Equal" and len(a.args) == 2:
            l, r = a.args
            if isinstance(l, wl.Call) and isinstance(l.head, wl.Sym):
                if l.head.name == "ConjugateTranspose" and len(l.args) == 1 and isinstance(l.args[0], wl.Sym) and r == l.args[0]:
                    mat_syms.add(r.name); add_prop(r.name, "hermitian")
                elif l.head.name == "Transpose" and len(l.args) == 1 and isinstance(l.args[0], wl.Sym) and r == l.args[0]:
                    mat_syms.add(r.name); add_prop(r.name, "symmetric")
                elif l.head.name == "Dot" and len(l.args) == 2 and isinstance(r, wl.Call) and isinstance(r.head, wl.Sym) and r.head.name == "IdentityMatrix":
                    a0, a1 = l.args
                    if isinstance(a0, wl.Call) and isinstance(a0.head, wl.Sym) and a0.head.name == "ConjugateTranspose" and a0.args == (a1,) and isinstance(a1, wl.Sym):
                        mat_syms.add(a1.name); add_prop(a1.name, "unitary")
                    elif isinstance(a0, wl.Call) and isinstance(a0.head, wl.Sym) and a0.head.name == "Transpose" and a0.args == (a1,) and isinstance(a1, wl.Sym):
                        mat_syms.add(a1.name); add_prop(a1.name, "orthogonal")
                    elif a0 == a1 and isinstance(a0, wl.Sym):
                        mat_syms.add(a0.name); add_prop(a0.name, "involution")
                elif l.head.name == "Dot" and len(l.args) == 2 and isinstance(l.args[0], wl.Sym) and isinstance(l.args[1], wl.Sym):
                    if isinstance(r, wl.Call) and isinstance(r.head, wl.Sym) and r.head.name == "Dot" and r.args == (l.args[1], l.args[0]):
                        comm_pairs.append((l.args[0].name, l.args[1].name))
                        mat_syms.add(l.args[0].name); mat_syms.add(l.args[1].name)
                    elif l.args[0] == l.args[1] and r == l.args[0]:
                        mat_syms.add(l.args[0].name); add_prop(l.args[0].name, "projector")
        elif h == "Unequal" and len(a.args) == 2:
            l, r = a.args
            if isinstance(l, wl.Call) and isinstance(l.head, wl.Sym) and l.head.name == "Det" and len(l.args) == 1 and isinstance(l.args[0], wl.Sym):
                if isinstance(r, wl.Num) and r.raw in ("0", "0.0"):
                    mat_syms.add(l.args[0].name); add_prop(l.args[0].name, "invertible")

    all_asts = [x for x in ([lhs_ast, rhs_ast, claim_ast] + list(mat_assum_asts)) if x is not None]

    # Collect undeclared matrix symbols used inside matrix heads
    dim_syms: Set[str] = set()

    def scan_dims(n: Any) -> None:
        if isinstance(n, wl.Call) and isinstance(n.head, wl.Sym):
            if n.head.name == "IdentityMatrix" and len(n.args) == 1 and isinstance(n.args[0], wl.Sym):
                dim_syms.add(n.args[0].name)
            elif n.head.name == "Matrices" and n.args and isinstance(n.args[0], wl.Lst):
                for x in n.args[0].items:
                    if isinstance(x, wl.Sym):
                        dim_syms.add(x.name)
            elif n.head.name == "Vectors" and n.args and isinstance(n.args[0], wl.Sym):
                dim_syms.add(n.args[0].name)
            for a in n.args:
                scan_dims(a)
        elif isinstance(n, wl.Lst):
            for x in n.items:
                scan_dims(x)

    def scan_mats(n: Any) -> None:
        if isinstance(n, wl.Call) and isinstance(n.head, wl.Sym):
            h = n.head.name
            if h in _MAT_HEADS - {"MatrixPower", "IdentityMatrix"}:
                for a in n.args:
                    if isinstance(a, wl.Sym) and a.name not in wl.DOMAIN_NAMES and a.name not in vec_syms and a.name not in scalar_sym_names:
                        mat_syms.add(a.name)
                    scan_mats(a)
            elif h == "MatrixPower" and n.args:
                if isinstance(n.args[0], wl.Sym) and n.args[0].name not in wl.DOMAIN_NAMES and n.args[0].name not in vec_syms:
                    mat_syms.add(n.args[0].name)
                scan_mats(n.args[0])
            elif h in _MAT_PRED_MAP and len(n.args) == 1:
                if isinstance(n.args[0], wl.Sym) and n.args[0].name not in vec_syms:
                    mat_syms.add(n.args[0].name)
                scan_mats(n.args[0])
            elif h in ("Plus", "Times", "Equal", "Unequal", "Less", "LessEqual", "Greater", "GreaterEqual", "And", "Or", "Not", "Power"):
                for a in n.args:
                    scan_mats(a)
        elif isinstance(n, wl.Lst):
            for x in n.items:
                scan_mats(x)

    for ast in all_asts:
        scan_dims(ast)
        scan_mats(ast)

    mat_syms -= vec_syms
    mat_syms -= dim_syms

    default_dim = "__quod_n__"
    for s in mat_syms:
        if s not in mat_dims:
            mat_dims[s] = (default_dim, default_dim)
        add_field(s, "untyped")
    for v in vec_syms:
        if v not in mat_dims:
            mat_dims[v] = (default_dim, 1)
        add_field(v, "untyped")

    sq_props = {"symmetric", "antisymmetric", "hermitian", "antihermitian", "unitary", "orthogonal", "pd", "psd", "diagonal", "normal", "invertible", "projector", "involution"}
    for s in mat_syms:
        if mat_props.get(s, set()) & sq_props:
            if not unify(mat_dims[s][0], mat_dims[s][1]):
                shape_ok = False

    def expr_shape(n: Any) -> Optional[Tuple[Any, Any]]:
        nonlocal shape_ok
        if isinstance(n, wl.Sym):
            return mat_dims.get(n.name)
        if isinstance(n, wl.Num):
            return None
        if isinstance(n, wl.Call) and isinstance(n.head, wl.Sym):
            h = n.head.name
            if h == "IdentityMatrix" and len(n.args) == 1:
                d = dim_atom(n.args[0])
                return (d, d)
            if h in ("Transpose", "ConjugateTranspose", "PseudoInverse") and len(n.args) == 1:
                sh = expr_shape(n.args[0])
                return (sh[1], sh[0]) if sh else None
            if h in ("Inverse", "MatrixExp", "MatrixLog") and len(n.args) == 1:
                sh = expr_shape(n.args[0])
                if sh and not unify(sh[0], sh[1]):
                    shape_ok = False
                return sh
            if h == "MatrixPower" and len(n.args) == 2:
                sh = expr_shape(n.args[0])
                if sh and not unify(sh[0], sh[1]):
                    shape_ok = False
                return sh
            if h in ("Tr", "Det") and len(n.args) == 1:
                sh = expr_shape(n.args[0])
                if sh and not unify(sh[0], sh[1]):
                    shape_ok = False
                return None
            if h == "Dot":
                cur = expr_shape(n.args[0]) if n.args else None
                for a in n.args[1:]:
                    nxt = expr_shape(a)
                    if cur is None:
                        cur = nxt
                    elif nxt is not None:
                        if find_r(cur[0]) == 1 and find_r(cur[1]) == 1 and find_r(nxt[0]) != 1:
                            cur = nxt  # A number, as from x . y, times what follows.
                        elif find_r(cur[1]) == 1 and find_r(cur[0]) != 1 and find_r(nxt[0]) != 1:
                            # A vector on the left stands as a row, and what comes out is a vector again.
                            if not unify(cur[0], nxt[0]):
                                shape_ok = False
                            cur = (nxt[1], cur[1])
                        else:
                            if not unify(cur[1], nxt[0]):
                                shape_ok = False
                            cur = (cur[0], nxt[1])
                return cur
            if h == "Plus":
                cur = None
                for a in n.args:
                    nxt = expr_shape(a)
                    if nxt is not None:
                        if cur is None:
                            cur = nxt
                        else:
                            if not unify(cur[0], nxt[0]) or not unify(cur[1], nxt[1]):
                                shape_ok = False
                return cur
            if h in ("Times", "Divide"):
                cur = None
                for a in n.args:
                    nxt = expr_shape(a)
                    if nxt is not None and nxt != (1, 1):
                        cur = nxt
                return cur
            if h == "Power" and n.args:
                return expr_shape(n.args[0])
            if h in ("Greater", "GreaterEqual", "Less", "LessEqual", "Equal", "Unequal", "And", "Or", "Not"):
                for a in n.args:
                    expr_shape(a)
                return None
        return None

    if is_equation and lhs_ast is not None and rhs_ast is not None:
        sa = expr_shape(lhs_ast)
        sb = expr_shape(rhs_ast)
        if sa and sb and sa != (1, 1) and sb != (1, 1):
            if not unify(sa[0], sb[0]) or not unify(sa[1], sb[1]):
                shape_ok = False
    for ast in all_asts:
        if isinstance(ast, wl.Call) and isinstance(ast.head, wl.Sym) and ast.head.name in ("Equal", "Unequal") and len(ast.args) == 2:
            sa = expr_shape(ast.args[0])
            sb = expr_shape(ast.args[1])
            if sa and sb and sa != (1, 1) and sb != (1, 1):
                if not unify(sa[0], sb[0]) or not unify(sa[1], sb[1]):
                    shape_ok = False
        elif isinstance(ast, wl.Call) and isinstance(ast.head, wl.Sym) and ast.head.name in _MAT_PRED_MAP and len(ast.args) == 1:
            sa = expr_shape(ast.args[0])
            if sa and not unify(sa[0], sa[1]):
                shape_ok = False
        else:
            expr_shape(ast)

    if not shape_ok:
        return make_answer("SHAPES")
    if not mat_syms and not vec_syms and not dim_syms:
        return make_answer("INCONCLUSIVE")

    # Symbolic canonicalization pass (for equations without tolerance)
    def sym_norm(n: Any) -> Any:
        if isinstance(n, wl.Call) and isinstance(n.head, wl.Sym):
            h = n.head.name
            args = tuple(sym_norm(a) for a in n.args)
            if h in ("Transpose", "ConjugateTranspose") and len(args) == 1:
                x = args[0]
                if isinstance(x, wl.Sym):
                    ps = mat_props.get(x.name, set())
                    if h == "ConjugateTranspose" and "hermitian" in ps:
                        return x
                    if h == "ConjugateTranspose" and "antihermitian" in ps:
                        return wl.Call(wl.Sym("Times"), (wl.Num("-1"), x))
                    if h == "Transpose" and "symmetric" in ps:
                        return x
                    if h == "Transpose" and "antisymmetric" in ps:
                        return wl.Call(wl.Sym("Times"), (wl.Num("-1"), x))
                if isinstance(x, wl.Call) and isinstance(x.head, wl.Sym):
                    if x.head.name == h and len(x.args) == 1:
                        return x.args[0]
                    if x.head.name == "Dot":
                        rev = tuple(sym_norm(wl.Call(wl.Sym(h), (t,))) for t in reversed(x.args))
                        return wl.Call(wl.Sym("Dot"), rev)
                    if x.head.name == "Plus":
                        return wl.Call(wl.Sym("Plus"), tuple(sym_norm(wl.Call(wl.Sym(h), (t,))) for t in x.args))
                    if x.head.name == "IdentityMatrix":
                        return x
                return wl.Call(wl.Sym(h), args)
            if h == "Tr" and len(args) == 1:
                x = args[0]
                if isinstance(x, wl.Call) and isinstance(x.head, wl.Sym):
                    if x.head.name == "Transpose" and len(x.args) == 1:
                        return sym_norm(wl.Call(wl.Sym("Tr"), x.args))
                    if x.head.name == "Plus":
                        return wl.Call(wl.Sym("Plus"), tuple(sym_norm(wl.Call(wl.Sym("Tr"), (t,))) for t in x.args))
                    if x.head.name == "Dot" and len(x.args) >= 2:
                        rots = [x.args[k:] + x.args[:k] for k in range(len(x.args))]
                        best = min(rots, key=repr)
                        return wl.Call(wl.Sym("Tr"), (wl.Call(wl.Sym("Dot"), best),))
                return wl.Call(wl.Sym("Tr"), args)
            if h == "Det" and len(args) == 1:
                x = args[0]
                if isinstance(x, wl.Call) and isinstance(x.head, wl.Sym) and x.head.name == "Transpose" and len(x.args) == 1:
                    return sym_norm(wl.Call(wl.Sym("Det"), x.args))
            if h == "Inverse" and len(args) == 1:
                x = args[0]
                if isinstance(x, wl.Call) and isinstance(x.head, wl.Sym):
                    if x.head.name == "Inverse" and len(x.args) == 1:
                        return x.args[0]
                    if x.head.name == "IdentityMatrix":
                        return x
            if h == "Dot":
                flat: List[Any] = []
                for a in args:
                    if isinstance(a, wl.Call) and isinstance(a.head, wl.Sym) and a.head.name == "IdentityMatrix":
                        continue
                    flat.append(a)
                if not flat:
                    return args[0]
                return flat[0] if len(flat) == 1 else wl.Call(wl.Sym("Dot"), tuple(flat))
            return wl.Call(wl.Sym(h), args)
        return n

    if is_equation and tolerance is None and lhs_ast is not None and rhs_ast is not None:
        if sym_norm(lhs_ast) == sym_norm(rhs_ast):
            return make_answer("VERIFIED" if assum_state == "fine" else "UNSURE_ASSUMPTIONS")

    # === Randomized Concrete Matrix Sampling ===
    all_dim_keys = sorted({find_r(d) for sh in mat_dims.values() for d in sh if not isinstance(find_r(d), int)})
    has_rect = len(all_dim_keys) > 1
    scalar_vars = [
        s for s in _free_vars([ctx.to_sympy(a, evaluate=False) for a in ([lhs_ast, rhs_ast, claim_ast] if is_equation else [claim_ast]) if a is not None])
        if s.name not in mat_syms and s.name not in vec_syms and s.name not in dim_syms
    ]
    uses_inv = any(_ast_has_head(a, {"Inverse", "MatrixLog"}) for a in all_asts)

    traces = {a.args[0].args[0].name: float(ctx._parse_number(a.args[1])) for a in mat_assum_asts
              if _head_name(a) == "Equal" and len(a.args) == 2 and _head_name(a.args[0]) == "Tr" and isinstance(a.args[0].args[0], wl.Sym) and isinstance(a.args[1], wl.Num)}

    def choose_sizes() -> List[Dict[Any, int]]:
        if not all_dim_keys:
            return [{} for _ in range(7)]
        if not has_rect:
            d = all_dim_keys[0]
            return [{d: n} for n in (2, 2, 3, 3, 3, 4, 4)]
        pool = [(2, 3, 4), (3, 2, 4), (4, 2, 3), (2, 4, 3), (3, 4, 2), (4, 3, 2), (2, 3, 4)]
        return [{dk: pool[i][j % 3] for j, dk in enumerate(all_dim_keys)} for i in range(7)]

    def draw_raw(r: int, c: int, fld: str, int_mode: bool = False) -> Any:
        if int_mode:
            re_m = np.array([[rng.randint(-3, 3) for _ in range(c)] for _ in range(r)], dtype=np.complex128)
            if fld == "real":
                return re_m
            im_m = np.array([[rng.randint(-2, 2) for _ in range(c)] for _ in range(r)], dtype=np.complex128)
            return re_m + 1j * im_m
        re_m = np.array([[rng.uniform(-1.5, 1.5) for _ in range(c)] for _ in range(r)], dtype=np.complex128)
        if fld == "real":
            return re_m
        im_m = np.array([[rng.uniform(-1.5, 1.5) for _ in range(c)] for _ in range(r)], dtype=np.complex128)
        return re_m + 1j * im_m

    def draw_matrix(r: int, c: int, fld_in: str, props: Set[str], trial_idx: int, int_mode: bool = False) -> Any:
        fld = "real" if fld_in == "real" else "complex"
        if r != c:
            return draw_raw(r, c, fld, int_mode)
        id_m = np.eye(r, dtype=np.complex128)
        if "pd" in props:
            g = draw_raw(r, r, fld, False)
            return (g.T @ g if fld == "real" else g.conj().T @ g) + 0.5 * id_m
        if "psd" in props:
            if trial_idx % 2 == 0 and r >= 2:
                g = draw_raw(r - 1, r, fld, False)
                return g.T @ g if fld == "real" else g.conj().T @ g
            g = draw_raw(r, r, fld, False)
            return (g.T @ g if fld == "real" else g.conj().T @ g) + 0.3 * id_m
        if "unitary" in props:
            g = draw_raw(r, r, "complex", False)
            h = 0.5 * (g + g.conj().T)
            return _np_expm(1j * h)
        if "orthogonal" in props:
            g = draw_raw(r, r, "real", False)
            h = 0.5 * (g - g.T)
            u = _np_expm(h).real.astype(np.complex128)
            if trial_idx % 2 == 1:
                u[0, :] = -u[0, :]
            return u
        if "hermitian" in props:
            g = draw_raw(r, r, fld, int_mode)
            return 0.5 * (g + (g.T if fld == "real" else g.conj().T))
        if "antihermitian" in props:
            g = draw_raw(r, r, fld, int_mode)
            return 0.5 * (g - (g.T if fld == "real" else g.conj().T))
        if "symmetric" in props:
            g = draw_raw(r, r, fld, int_mode)
            return 0.5 * (g + g.T)
        if "antisymmetric" in props:
            g = draw_raw(r, r, fld, int_mode)
            return 0.5 * (g - g.T)
        if "diagonal" in props:
            vals = [rng.uniform(-2, 2) if fld == "real" else rng.uniform(-2, 2) + 1j * rng.uniform(-2, 2) for _ in range(r)]
            return np.diag(np.array(vals, dtype=np.complex128))
        if "normal" in props:
            g = draw_raw(r, r, fld, False)
            u = _np_expm(0.5 * (g - g.T) if fld == "real" else 0.5j * (g + g.conj().T))
            vals = [rng.uniform(-2, 2) if fld == "real" else rng.uniform(-2, 2) + 1j * rng.uniform(-2, 2) for _ in range(r)]
            return u @ np.diag(np.array(vals, dtype=np.complex128)) @ u.conj().T
        if "projector" in props:
            g = draw_raw(r, r, fld, False)
            u = _np_expm(0.5 * (g - g.T) if fld == "real" else 0.5j * (g + g.conj().T))
            vals = [rng.choice([0.0, 1.0]) for _ in range(r)]
            return u @ np.diag(np.array(vals, dtype=np.complex128)) @ u.conj().T
        if "involution" in props:
            g = draw_raw(r, r, fld, False)
            u = _np_expm(0.5 * (g - g.T) if fld == "real" else 0.5j * (g + g.conj().T))
            vals = [rng.choice([-1.0, 1.0]) for _ in range(r)]
            return u @ np.diag(np.array(vals, dtype=np.complex128)) @ u.conj().T
        if "invertible" in props or uses_inv:
            for _ in range(12):
                m = draw_raw(r, r, fld, int_mode)
                if abs(np.linalg.det(m)) > 1e-3:
                    return m
            return draw_raw(r, r, fld, False) + 2.0 * id_m
        for _ in range(6):
            m = draw_raw(r, r, fld, int_mode)
            if not int_mode or abs(np.linalg.det(m)) > 0.5:
                return m
        return m

    # Quantities of which the context does not say that they are real or positive, drawn so all the same.
    meant: Dict[str, Set[str]] = {"real": set(), "positive": set(), "entries": set()}

    def draw_values(dmap: Dict[Any, int], trial_idx: int, field_override: Optional[str] = None, extra_prop: Optional[str] = None, force_commute: bool = False, int_mode: bool = False) -> Dict[str, Any]:
        vals: Dict[str, Any] = {}
        for dk, dv in dmap.items():
            if isinstance(dk, str):
                vals[dk] = dv
        for sv in scalar_vars:
            p = assump_map.get(sv.name, {})
            if int_mode:
                vals[sv.name] = float(rng.randint(1, 4))
            elif p.get("integer"):
                vals[sv.name] = float(rng.randint(1, 5))
            elif p.get("positive"):
                vals[sv.name] = rng.uniform(0.4, 2.5)
            elif p.get("negative"):
                vals[sv.name] = -rng.uniform(0.4, 2.5)
            elif p.get("real"):
                vals[sv.name] = rng.uniform(0.4, 2.5) * rng.choice([-1.0, 1.0])
            elif sv.name in meant["positive"]:
                vals[sv.name] = rng.uniform(0.4, 2.5)
            elif sv.name in meant["real"]:
                vals[sv.name] = rng.uniform(0.4, 2.5) * rng.choice([-1.0, 1.0])
            else:
                th = rng.uniform(-math.pi, math.pi)
                vals[sv.name] = rng.uniform(0.4, 2.5) * complex(math.cos(th), math.sin(th))
        dim_of = lambda x: dmap.get(find_r(x), find_r(x)) if not isinstance(find_r(x), int) else find_r(x)
        for ds in dim_syms:
            dv = dim_of(ds)
            if isinstance(dv, int):
                vals[ds] = dv
        # Build commuting cliques per compatible square dimension so X.Y == Y.X works alongside rectangular matrices
        clique_map: Dict[str, int] = {}
        clique_u: Dict[int, Any] = {}
        if force_commute or comm_pairs:
            if force_commute:
                sq_all = [s for s in sorted(mat_syms) if dim_of(mat_dims[s][0]) == dim_of(mat_dims[s][1])]
                edges = [(s1, s2) for i, s1 in enumerate(sq_all) for s2 in sq_all[i + 1 :] if dim_of(mat_dims[s1][0]) == dim_of(mat_dims[s2][0])]
            else:
                edges = list(comm_pairs)
            nodes = sorted({s for pair in edges for s in pair})
            visited: Set[str] = set()
            cid = 0
            for seed in nodes:
                if seed in visited:
                    continue
                comp: List[str] = []
                stack = [seed]
                while stack:
                    cur = stack.pop()
                    if cur in visited:
                        continue
                    visited.add(cur)
                    comp.append(cur)
                    for e1, e2 in edges:
                        if e1 == cur and e2 not in visited:
                            stack.append(e2)
                        elif e2 == cur and e1 not in visited:
                            stack.append(e1)
                if len(comp) >= 2:
                    dim_n = int(dim_of(mat_dims[comp[0]][0]))
                    if all(int(dim_of(mat_dims[m][0])) == dim_n and int(dim_of(mat_dims[m][1])) == dim_n for m in comp):
                        cid += 1
                        fld_c = "real" if field_override == "real" else "complex"
                        gc = draw_raw(dim_n, dim_n, fld_c, False)
                        clique_u[cid] = _np_expm(0.5 * (gc - gc.T) if fld_c == "real" else 0.5j * (gc + gc.conj().T))
                        for m in comp:
                            clique_map[m] = cid
        for s in sorted(mat_syms):
            r = int(dim_of(mat_dims[s][0]))
            c = int(dim_of(mat_dims[s][1]))
            fld = field_override if field_override is not None else "real" if s in meant["entries"] else mat_field.get(s, "untyped")
            ps = set(mat_props.get(s, set()))
            if extra_prop:
                ps.add(extra_prop)
            if s in clique_map:
                u_mat = clique_u[clique_map[s]]
                is_real_spec = (fld == "real") or bool(ps & {"hermitian", "symmetric", "pd", "psd"})
                spec = [rng.uniform(0.5, 2.5) if "pd" in ps else (rng.uniform(-2, 2) if is_real_spec else rng.uniform(-2, 2) + 1j * rng.uniform(-2, 2)) for _ in range(r)]
                vals[s] = u_mat @ np.diag(np.array(spec, dtype=np.complex128)) @ u_mat.conj().T
            else:
                vals[s] = draw_matrix(r, c, fld, ps, trial_idx, int_mode)
        for s, wanted in traces.items():
            # A trace that is stated, as Tr[rho] == 1, is met by a multiple of the matrix, or by adding one of the identity.
            m = vals.get(s)
            if isinstance(m, np.ndarray) and m.shape[0] == m.shape[1] and not mat_props.get(s, set()) & {"unitary", "orthogonal", "projector", "involution"} and s not in clique_map:
                now = complex(np.trace(m))
                if wanted > 0 and now.real > 1e-6 and abs(now.imag) < 1e-9:
                    vals[s] = m * (wanted / now.real)
                elif not mat_props.get(s, set()) & {"pd", "psd", "antihermitian", "antisymmetric"}:
                    vals[s] = m + (wanted - now) / m.shape[0] * np.eye(m.shape[0], dtype=np.complex128)
        for v in sorted(vec_syms):
            r = int(dim_of(mat_dims[v][0]))
            fld = field_override if field_override is not None else "real" if v in meant["entries"] else mat_field.get(v, "untyped")
            vals[v] = draw_raw(r, 1, "real" if fld == "real" else "complex", int_mode)
        return vals

    def squeeze1(x: Any) -> Any:
        if isinstance(x, np.ndarray) and x.shape == (1, 1):
            return complex(x[0, 0])
        return x

    def mat_prop_num(prop: str, m: Any) -> bool:
        if not isinstance(m, np.ndarray) or m.ndim != 2 or m.shape[0] != m.shape[1]:
            return False
        n = m.shape[0]
        id_m = np.eye(n, dtype=np.complex128)
        scale = max(1.0, float(np.max(np.abs(m))))
        tol_p = 1e-7
        if prop == "hermitian":
            return float(np.max(np.abs(m - m.conj().T))) <= tol_p * scale
        if prop == "antihermitian":
            return float(np.max(np.abs(m + m.conj().T))) <= tol_p * scale
        if prop == "symmetric":
            return float(np.max(np.abs(m - m.T))) <= tol_p * scale
        if prop == "antisymmetric":
            return float(np.max(np.abs(m + m.T))) <= tol_p * scale
        if prop == "unitary":
            return float(np.max(np.abs(m.conj().T @ m - id_m))) <= tol_p * scale
        if prop == "orthogonal":
            return float(np.max(np.abs(m.imag))) <= tol_p * scale and float(np.max(np.abs(m.T @ m - id_m))) <= tol_p * scale
        if prop == "pd":
            if float(np.max(np.abs(m - m.conj().T))) > tol_p * scale:
                return False
            eigs = np.linalg.eigvalsh(0.5 * (m + m.conj().T))
            return float(np.min(eigs)) > 1e-9
        if prop == "psd":
            if float(np.max(np.abs(m - m.conj().T))) > tol_p * scale:
                return False
            eigs = np.linalg.eigvalsh(0.5 * (m + m.conj().T))
            return float(np.min(eigs)) > -1e-7 * scale
        if prop == "diagonal":
            return float(np.max(np.abs(m - np.diag(np.diag(m))))) <= tol_p * scale
        if prop == "normal":
            return float(np.max(np.abs(m @ m.conj().T - m.conj().T @ m))) <= tol_p * scale * scale
        if prop == "invertible":
            return abs(np.linalg.det(m)) > 1e-10
        return False

    def eval_mat(n: Any, vals: Dict[str, Any]) -> Any:
        if isinstance(n, wl.Num):
            return float(ctx._parse_number(n))
        if isinstance(n, wl.Sym):
            if n.name == "I":
                return 1j
            if n.name == "Pi":
                return math.pi
            if n.name == "E":
                return math.e
            if n.name in vals:
                return vals[n.name]
            return None
        if isinstance(n, wl.Call) and isinstance(n.head, wl.Sym):
            h = n.head.name
            if h in _MAT_PRED_MAP and len(n.args) == 1:
                m = eval_mat(n.args[0], vals)
                return None if m is None else mat_prop_num(_MAT_PRED_MAP[h], m)
            if h == "IdentityMatrix" and len(n.args) == 1:
                k = eval_mat(n.args[0], vals)
                return None if k is None else np.eye(int(round(complex(k).real)), dtype=np.complex128)
            if h == "Transpose" and len(n.args) == 1:
                m = eval_mat(n.args[0], vals)
                return None if m is None else (m.T if isinstance(m, np.ndarray) else m)
            if h == "ConjugateTranspose" and len(n.args) == 1:
                m = eval_mat(n.args[0], vals)
                return None if m is None else (m.conj().T if isinstance(m, np.ndarray) else complex(m).conjugate())
            if h == "Inverse" and len(n.args) == 1:
                m = eval_mat(n.args[0], vals)
                return None if not isinstance(m, np.ndarray) else np.linalg.inv(m)
            if h == "PseudoInverse" and len(n.args) == 1:
                m = eval_mat(n.args[0], vals)
                return None if not isinstance(m, np.ndarray) else np.linalg.pinv(m)
            if h == "MatrixExp" and len(n.args) == 1:
                m = eval_mat(n.args[0], vals)
                return None if not isinstance(m, np.ndarray) else _np_expm(m)
            if h == "MatrixPower" and len(n.args) == 2:
                m = eval_mat(n.args[0], vals)
                k = eval_mat(n.args[1], vals)
                if not isinstance(m, np.ndarray) or k is None:
                    return None
                return np.linalg.matrix_power(m, int(round(complex(k).real)))
            if h == "Tr" and len(n.args) == 1:
                m = eval_mat(n.args[0], vals)
                return None if not isinstance(m, np.ndarray) else complex(np.trace(m))
            if h == "Det" and len(n.args) == 1:
                m = eval_mat(n.args[0], vals)
                return None if not isinstance(m, np.ndarray) else complex(np.linalg.det(m))
            if h == "KroneckerProduct" and len(n.args) == 2:
                a = eval_mat(n.args[0], vals)
                b = eval_mat(n.args[1], vals)
                return None if (not isinstance(a, np.ndarray) or not isinstance(b, np.ndarray)) else np.kron(a, b)
            if h == "Dot":
                acc = eval_mat(n.args[0], vals)
                for a in n.args[1:]:
                    nxt = eval_mat(a, vals)
                    if acc is None or nxt is None:
                        return None
                    if isinstance(acc, np.ndarray) and isinstance(nxt, np.ndarray):
                        if acc.shape == (1, 1) and nxt.shape[0] > 1:
                            acc = acc[0, 0] * nxt
                        elif acc.ndim == 2 and acc.shape[0] > 1 and acc.shape[1] == 1 and nxt.shape[0] > 1:
                            acc = (acc.T @ nxt).T
                        else:
                            acc = acc @ nxt
                    else:
                        acc = squeeze1(acc) * squeeze1(nxt)
                return acc
            if h == "Plus":
                items = [eval_mat(a, vals) for a in n.args]
                if any(x is None for x in items):
                    return None
                if any(isinstance(x, np.ndarray) and x.shape != (1, 1) for x in items):
                    acc = items[0]
                    for x in items[1:]:
                        acc = acc + squeeze1(x)
                    return acc
                return sum(squeeze1(x) for x in items)
            if h == "Times":
                items = [eval_mat(a, vals) for a in n.args]
                if any(x is None for x in items):
                    return None
                acc = squeeze1(items[0])
                for x in items[1:]:
                    acc = acc * squeeze1(x)
                return acc
            if h == "Divide" and len(n.args) == 2:
                a = eval_mat(n.args[0], vals)
                b = eval_mat(n.args[1], vals)
                if a is None or b is None:
                    return None
                return squeeze1(a) / squeeze1(b)
            if h == "Power" and len(n.args) == 2:
                a = eval_mat(n.args[0], vals)
                b = eval_mat(n.args[1], vals)
                if a is None or b is None:
                    return None
                return squeeze1(a) ** squeeze1(b)
            if h == "Conjugate" and len(n.args) == 1:
                a = eval_mat(n.args[0], vals)
                return None if a is None else np.conjugate(a)
            if h in ("Greater", "GreaterEqual", "Less", "LessEqual", "Equal", "Unequal") and len(n.args) == 2:
                l = squeeze1(eval_mat(n.args[0], vals))
                r = squeeze1(eval_mat(n.args[1], vals))
                if l is None or r is None:
                    return None
                lc, rc = complex(l), complex(r)
                if h == "Greater":
                    return lc.real > rc.real + 1e-9 * max(1.0, abs(rc.real)) and abs(lc.imag) < 1e-7
                if h == "GreaterEqual":
                    return lc.real >= rc.real - 1e-9 * max(1.0, abs(rc.real)) and abs(lc.imag) < 1e-7
                if h == "Less":
                    return lc.real < rc.real - 1e-9 * max(1.0, abs(rc.real)) and abs(lc.imag) < 1e-7
                if h == "LessEqual":
                    return lc.real <= rc.real + 1e-9 * max(1.0, abs(rc.real)) and abs(lc.imag) < 1e-7
                if h == "Equal":
                    return abs(lc - rc) <= 1e-7 * max(1.0, abs(lc), abs(rc))
                if h == "Unequal":
                    return abs(lc - rc) > 1e-7 * max(1.0, abs(lc), abs(rc))
            # Any other function of numbers alone.
            if not wl._collect_ast_symbols(n, ctx, set()) & (mat_syms | vec_syms) and not _ast_has_head(n, _ALL_MAT_OP_HEADS):
                value = ctx.to_sympy(n)
                if isinstance(value, sp.Expr) and all(v.name in vals for v in value.free_symbols):
                    number = _eval_numeric(value, {v: sp.sympify(vals[v.name]) for v in value.free_symbols})
                    return None if number is None else complex(number)
        return None

    def asked_of(ast: Any) -> Set[str]:
        """The quantities something is about: all its names but sizes."""
        return {s for s in wl._collect_ast_symbols(ast, ctx, set()) if s not in dim_syms and s not in wl.DOMAIN_NAMES and s not in ("I", "Pi", "E")}

    # What the assumptions and equations demand of the quantities of the step, directly or through each other.
    demands: List[Any] = [a for a in list(mat_assum_asts) + list(scalar_equations)
                          if not (isinstance(a, wl.Call) and isinstance(a.head, wl.Sym) and a.head.name == "Element")]
    bearing: Set[str] = set()
    for one in (lhs_ast, rhs_ast, claim_ast):
        if one is not None:
            bearing |= asked_of(one)
    relevant: List[Any] = []
    grew = True
    while grew:
        grew = False
        for a in list(demands):
            if asked_of(a) & bearing:
                demands.remove(a)
                relevant.append(a)
                bearing |= asked_of(a)
                grew = True
    related = [p for p in scalar_assum_parts if {s.name for s in getattr(p, "free_symbols", ())} & (bearing - dim_syms)]

    def equal_mat(node: Any, vals: Dict[str, Any]) -> Optional[bool]:
        l, r = squeeze1(eval_mat(node.args[0], vals)), squeeze1(eval_mat(node.args[1], vals))
        if l is None or r is None:
            return None
        if isinstance(l, np.ndarray) != isinstance(r, np.ndarray):
            # A matrix set equal to the number 0 is the zero matrix. No other number stands for one.
            array, number = (l, r) if isinstance(l, np.ndarray) else (r, l)
            if complex(number) != 0:
                return None
            l, r = array, np.zeros_like(array)
        a, b = np.asarray(l, dtype=np.complex128), np.asarray(r, dtype=np.complex128)
        if a.shape != b.shape:
            return None
        return float(np.max(np.abs(a - b))) <= 1e-7 * max(1.0, float(np.max(np.abs(a))), float(np.max(np.abs(b))))

    def not_met(vals: Dict[str, Any]) -> List[Any]:
        """The assumptions and equations that the drawn values are not seen to satisfy."""
        out: List[Any] = []
        for a in relevant:
            try:
                same = isinstance(a, wl.Call) and isinstance(a.head, wl.Sym) and a.head.name == "Equal" and len(a.args) == 2
                held = equal_mat(a, vals) if same else eval_mat(a, vals)
            except Exception:
                held = None
            if held is None or not bool(held):
                out.append(a)
        for p in related:
            try:
                if getattr(p.func, "__name__", "") == "Element" and len(p.args) == 2 and str(p.args[1]) == "Reals" and isinstance(p.args[0], sp.Symbol):
                    value = vals.get(p.args[0].name)
                    if value is None or complex(value).imag != 0:
                        out.append(p)
                    continue
                names = {s: vals.get(s.name) for s in p.free_symbols}
                held = None if any(v is None for v in names.values()) else _eval_pred(p, {s: mpmath.mpmathify(v) for s, v in names.items()})
            except Exception:
                held = None
            if held is not True:
                out.append(p)
        return out

    def said(a: Any) -> str:
        try:
            return ctx.format_latex(a if isinstance(a, sp.Basic) else ctx.to_sympy(a, evaluate=False))
        except Exception:
            return ""

    def run_trials(field_override: Optional[str] = None, extra_prop: Optional[str] = None, force_commute: bool = False, max_trials: int = 7, int_mode: bool = False,
                   placed: Optional[Dict[str, Any]] = None) -> Tuple[int, Optional[Tuple[Any, Any, Any]], List[Dict[Any, int]]]:
        sizes_list = choose_sizes()
        ok = 0
        used: List[Dict[Any, int]] = []
        tol_eff = 1e-7 if tolerance is None else tolerance
        # Values that don't satisfy what is assumed can't show the step to be wrong.
        unread: List[Any] = []
        for i in range(max_trials):
            dmap = sizes_list[i % len(sizes_list)]
            vals = {**draw_values(dmap, i, field_override, extra_prop, force_commute, int_mode), **(placed or {})}
            try:
                if is_equation and lhs_ast is not None and rhs_ast is not None:
                    lv = squeeze1(eval_mat(lhs_ast, vals))
                    rv = squeeze1(eval_mat(rhs_ast, vals))
                    if lv is None or rv is None:
                        continue
                    if isinstance(lv, np.ndarray) and isinstance(rv, np.ndarray) and lv.shape != rv.shape:
                        return 0, ("shapes", lv, rv), used
                    err = float(np.max(np.abs(np.asarray(lv) - np.asarray(rv))))
                    scale = max(1.0, float(np.max(np.abs(np.asarray(lv)))), float(np.max(np.abs(np.asarray(rv)))))
                    if not math.isfinite(err):
                        continue
                    if err <= tol_eff * scale:
                        ok += 1
                        used.append(dmap)
                    else:
                        broken = not_met(vals)
                        if not broken:
                            return ok, (vals, lv, rv), used
                        unread = unread or broken
                elif claim_ast is not None:
                    cv = eval_mat(claim_ast, vals)
                    if cv is True:
                        ok += 1
                        used.append(dmap)
                    elif cv is False:
                        broken = not_met(vals)
                        if not broken:
                            return ok, (vals, False, True), used
                        unread = unread or broken
            except (np.linalg.LinAlgError, ValueError, ZeroDivisionError):
                continue
        return ok, ("unread", unread, None) if unread else None, used

    def scalar_parts() -> Optional[_Parts]:
        said = list(scalar_assum_parts)
        for e in scalar_equations:
            try:
                said.append(ctx.to_sympy(e, evaluate=True))
            except Exception:
                pass
        numbers = {v.name for v in scalar_vars}
        said = [p for p in said if isinstance(p, sp.Basic) and all(v.name in numbers for v in p.free_symbols)]
        return _parts_of(said, [v for v in scalar_vars if v.name in bearing], [], assump_map, rng, deadline)

    pieces = scalar_parts()

    def run_all(field_override: Optional[str], extra_prop: Optional[str], force_commute: bool, max_trials: int, int_mode: bool) -> Tuple[int, Any, List[Dict[Any, int]]]:
        """The same, and then with numbers from each part of what the conditions allow them."""
        ok, bad, used = run_trials(field_override, extra_prop, force_commute, max_trials, int_mode)
        if pieces is None or bad is not None:
            return ok, bad, used
        if not pieces.all:
            return 0, None, used
        for point in pieces.points:
            placed = {v.name: (lambda z: z.real if z.imag == 0 else z)(complex(x.evalf(17))) for v, x in point.items()}
            more, bad, _ = run_trials(field_override, extra_prop, force_commute, 1, int_mode, placed)
            if bad is not None:
                return ok, bad, used
            if more == 0:
                return 0, None, used
            ok += more
        return ok, None, used

    # Random numbers meet a false inequality now and then, so seven tests would let one pass by luck. Two sides are never equal by luck.
    ok, bad, used_sizes = run_all(None, None, bool(comm_pairs), 7 if is_equation else 40, False)
    if bad is not None and isinstance(bad[0], str) and bad[0] == "shapes":
        return make_answer("SHAPES")
    if bad is not None and isinstance(bad[0], str):
        return make_answer("UNREAD_ASSUMPTIONS", {"unreadTeX": [t for t in map(said, bad[1][:2]) if t]})
    if bad is None:
        if not all_dim_keys:
            sizes_label = ""
        elif not has_rect and used_sizes:
            ns = sorted({v for dm in used_sizes for v in dm.values()})
            sizes_label = f"{ns[0]}×{ns[0]}" if len(ns) == 1 else f"{ns[0]}×{ns[0]}–{ns[-1]}×{ns[-1]}"
        else:
            sizes_label = "mixed rectangular"
        return make_answer("NUMERIC_OK", {"points": ok, "domainKind": "matrices", "sizes": sizes_label, "only": ""}) if ok > 0 else make_answer("INCONCLUSIVE")

    def fmt_val(v: Any) -> str:
        if isinstance(v, np.ndarray):
            arr = np.round(v.real, 5).tolist() if np.max(np.abs(v.imag)) < 1e-9 else np.round(v, 5).tolist()
            return str(arr)
        if isinstance(v, complex):
            return f"{v.real:.5g}" if abs(v.imag) < 1e-9 else f"{v.real:.5g} + {v.imag:.5g}*I"
        return str(v)

    # Where the context does not say that a number is positive, or whether a matrix is real, a paper may well mean it: Sqrt[c^2] == c, or
    # |x|^2 == x . x. So a difference counts only if it is there for positive numbers and real entries as well.
    unsaid = [v.name for v in scalar_vars if v.is_real is not True and not any(assump_map.get(v.name, {}).get(k) for k in ("real", "positive", "negative", "integer"))]
    loose = [m for m in sorted(mat_syms | vec_syms) if mat_field.get(m, "untyped") == "untyped" and not mat_props.get(m, set()) & {"unitary", "hermitian", "antihermitian", "normal"}]
    if unsaid or loose:
        def again(real: Sequence[str], positive: Sequence[str], entries: Sequence[str]) -> Tuple[int, Any]:
            meant.update(real=set(real), positive=set(positive), entries=set(entries))
            try:
                return run_all(None, None, bool(comm_pairs), 5, False)[:2]
            finally:
                meant.update(real=set(), positive=set(), entries=set())

        if again([], unsaid, loose)[1] is None:
            tries: List[Tuple[List[str], List[str], List[str]]] = [([], [], loose)] if loose else []
            tries += [([v], [], []) for v in unsaid[:4]] + [([], [v], []) for v in unsaid[:4]]
            if unsaid:
                tries += [(unsaid, [], []), ([], unsaid, [])] + ([(unsaid, [], loose), ([], unsaid, loose)] if loose else [])
            hit = next((t for t in tries for got in [again(*t)] if got[0] >= 3 and got[1] is None), None)
            if hit is None:
                return make_answer("INCONCLUSIVE")
            texts = [(f"Element[{_ident_display_name(v)}, Reals]", rf"{_ident_latex_name(v)} \in \mathbb{{R}}") for v in hit[0]]
            texts += [(f"{_ident_display_name(v)} > 0", f"{_ident_latex_name(v)} > 0") for v in hit[1]]
            for m in (m for m in hit[2] if any(wl._ast_contains_sym(q, m) for q in (lhs_ast, rhs_ast, claim_ast) if q is not None)):
                rows, cols = (_ident_display_name(str(find_r(d))) for d in mat_dims[m])
                texts.append((f"Element[{_ident_display_name(m)}, Vectors[{rows}, Reals]]", rf"{_ident_latex_name(m)} \in \mathbb{{R}}^{{{rows}}}") if m in vec_syms else
                             (f"Element[{_ident_display_name(m)}, Matrices[{{{rows}, {cols}}}, Reals]]", rf"{_ident_latex_name(m)} \in \mathbb{{R}}^{{{rows}\times {cols}}}"))
            return make_answer("CONDITIONAL", {
                "at": "" if hit[2] else ", ".join(f"{_ident_display_name(v)} = {fmt_val(bad[0][v])}" for v in unsaid[:3] if v in bad[0]),
                "leftValue": fmt_val(bad[1]), "rightValue": fmt_val(bad[2]),
                "condition": " && ".join(t for t, _ in texts), "conditionTeX": r" \text{ and } ".join(t for _, t in texts), "conditionProved": False})

    # Try small integer 2x2 counterexample when polynomial/rational
    if is_equation and not has_rect and not any(_ast_has_head(a, {"MatrixExp", "MatrixLog"}) for a in all_asts):
        _, bad_int, _ = run_trials(None, None, bool(comm_pairs), 6, True)
        if bad_int is not None and not isinstance(bad_int[0], str):
            bad = bad_int

    extra: Dict[str, Any] = {
        "at": ", ".join(f"{_ident_display_name(k)} = {fmt_val(bad[0][k])}" for k in sorted(mat_syms | vec_syms)[:3] if k in bad[0]),
        "leftValue": fmt_val(bad[1]),
        "rightValue": fmt_val(bad[2]),
    }

    # Matrix-aware constant ratio diagnosis
    if is_equation and not isinstance(bad[1], bool):
        a_flat = np.asarray(bad[1], dtype=np.complex128).ravel()
        b_flat = np.asarray(bad[2], dtype=np.complex128).ravel()
        nz = np.abs(b_flat) > 1e-7
        if np.any(nz):
            idx0 = int(np.argmax(nz))
            r0 = a_flat[idx0] / b_flat[idx0]
            if float(np.max(np.abs(a_flat - r0 * b_flat))) <= 1e-6 * max(1.0, float(np.max(np.abs(a_flat))), float(np.max(np.abs(b_flat)))):
                cands = [
                    (-1, sp.Integer(-1)), (2, sp.Integer(2)), (-2, sp.Integer(-2)),
                    (0.5, sp.Rational(1, 2)), (-0.5, sp.Rational(-1, 2)),
                    (4, sp.Integer(4)), (0.25, sp.Rational(1, 4)),
                    (1j, sp.I), (-1j, -sp.I),
                ]
                for cv, csym in cands:
                    if abs(r0 - cv) <= 1e-6 * max(1.0, abs(cv)):
                        extra_ok = 0
                        dmap0 = choose_sizes()[0]
                        for k in range(2):
                            vals2 = draw_values(dmap0, k + 10, None, None, bool(comm_pairs), False)
                            try:
                                l2 = np.asarray(squeeze1(eval_mat(lhs_ast, vals2)), dtype=np.complex128)
                                r2 = np.asarray(squeeze1(eval_mat(rhs_ast, vals2)), dtype=np.complex128)
                                if l2.shape == r2.shape and float(np.max(np.abs(l2 - cv * r2))) <= 1e-6 * max(1.0, float(np.max(np.abs(l2))), float(np.max(np.abs(r2)))):
                                    extra_ok += 1
                            except Exception:
                                pass
                        if extra_ok >= 2:
                            extra["relation"] = "ratio"
                            extra["factor"] = ctx.format_display(csym)
                            extra["factorTeX"] = ctx.format_latex(csym)
                        break

    # Probe missing assumptions
    is_cond = False
    untyped = [s for s in sorted(mat_syms | vec_syms) if mat_field.get(s, "untyped") == "untyped"]
    sq_mats = [s for s in sorted(mat_syms) if find_r(mat_dims[s][0]) == find_r(mat_dims[s][1])]
    if untyped:
        ok_r, bad_r, _ = run_all("real", None, bool(comm_pairs), 4, False)
        if ok_r >= 3 and bad_r is None:
            is_cond = True
            s0 = untyped[0]
            d0 = mat_dims[s0]
            d0_s = f"{{{_ident_display_name(str(d0[0]))}, {_ident_display_name(str(d0[1]))}}}"
            extra["condition"] = f"Element[{_ident_display_name(s0)}, Matrices[{d0_s}, Reals]]"
            extra["conditionTeX"] = rf"{_ident_latex_name(s0)} \in \mathbb{{R}}^{{{_ident_display_name(str(d0[0]))}\times {_ident_display_name(str(d0[1]))}}}"
            extra["conditionProved"] = False
    if not is_cond and len(sq_mats) >= 2 and not comm_pairs:
        ok_c, bad_c, _ = run_all(None, None, True, 4, False)
        if ok_c >= 3 and bad_c is None:
            p1, p2 = sq_mats[0], sq_mats[1]
            extra["condition"] = f"{_ident_display_name(p1)} . {_ident_display_name(p2)} == {_ident_display_name(p2)} . {_ident_display_name(p1)}"
            extra["conditionTeX"] = rf"{_ident_latex_name(p1)} \cdot {_ident_latex_name(p2)} = {_ident_latex_name(p2)} \cdot {_ident_latex_name(p1)}"
            extra["conditionProved"] = False
    if not is_cond and "condition" not in extra and sq_mats and not any(mat_props.get(s, set()) & {"hermitian", "symmetric"} for s in sq_mats):
        ok_h, bad_h, _ = run_all(None, "hermitian", False, 4, False)
        if ok_h >= 3 and bad_h is None:
            p1 = sq_mats[0]
            extra["condition"] = f"ConjugateTranspose[{_ident_display_name(p1)}] == {_ident_display_name(p1)}"
            extra["conditionTeX"] = rf"{_ident_latex_name(p1)}^{{\dagger}} = {_ident_latex_name(p1)}"
            extra["conditionProved"] = False
    if not is_cond and "condition" not in extra and sq_mats and not any(mat_props.get(s, set()) & {"unitary", "orthogonal"} for s in sq_mats):
        ok_u, bad_u, _ = run_all(None, "unitary", False, 4, False)
        if ok_u >= 3 and bad_u is None:
            p1 = sq_mats[0]
            d1 = _ident_display_name(str(find_r(mat_dims[p1][0])))
            extra["condition"] = f"ConjugateTranspose[{_ident_display_name(p1)}] . {_ident_display_name(p1)} == IdentityMatrix[{d1}]"
            extra["conditionTeX"] = rf"{_ident_latex_name(p1)}^{{\dagger}} \cdot {_ident_latex_name(p1)} = I_{{{d1}}}"
            extra["conditionProved"] = False

    return make_answer("CONDITIONAL" if is_cond else "COUNTEREXAMPLE", extra)


class _StepTimeout(BaseException):
    """Not an Exception, or one of the many fallbacks for a failed method would take it for a failure and go on without a limit."""


def _alarm_handler(signum: int, frame: Any) -> None:
    raise _StepTimeout("timed out")


def _with_timeout(seconds: float, fn: Any, default: Any = None) -> Any:
    if seconds <= 0:
        return default
    old = signal.signal(signal.SIGALRM, _alarm_handler)
    begun = time.monotonic()
    # A limit that was already running still counts.
    running = signal.getitimer(signal.ITIMER_REAL)[0]
    outer = signal.setitimer(signal.ITIMER_REAL, max(0.05, min(seconds, running) if running > 0 else seconds))[0]
    try:
        try:
            return fn()
        finally:
            signal.setitimer(signal.ITIMER_REAL, 0.0)
    except _StepTimeout:
        return default
    finally:
        signal.signal(signal.SIGALRM, old)
        # There is one timer, so a limit that was already running is set going again with what it has left.
        if outer > 0:
            signal.setitimer(signal.ITIMER_REAL, max(0.01, outer - (time.monotonic() - begun)))


_CALCULUS = ("D", "Integrate", "NIntegrate", "Sum", "NSum", "Product", "Limit", "Series")


def _ties_variables(step_asts: Sequence[Any], eq_asts: Sequence[Any], ctx: wl.WLContext) -> bool:
    """Whether a derivative or integral is taken of a symbol that an equation ties to its variable, as D[y, x] with y == x^2.
    Worked out, it treats the two as free of each other."""
    # Only an equation that differentiates nothing says how one symbol depends on another.
    names = [wl._collect_ast_symbols(e, ctx, set()) for e in eq_asts
             if not _ast_has_head(e, {"Derivative", "Dt", *_CALCULUS})]

    def linked(start: Set[str]) -> Set[str]:
        known = set(start)
        while True:
            grown = known.union(*[n for n in names if n & known])
            if grown == known:
                return known
            known = grown

    def visit(node: Any) -> bool:
        if isinstance(node, wl.Lst):
            return any(visit(x) for x in node.items)
        if not isinstance(node, wl.Call):
            return False
        head = node.head.name if isinstance(node.head, wl.Sym) else ""
        if head == "Dt":
            return True
        if head in _CALCULUS and len(node.args) > 1:
            by: Set[str] = set()
            for spec in node.args[1:]:
                if isinstance(spec, wl.Lst) and spec.items:
                    spec = spec.items[0]
                elif isinstance(spec, wl.Call) and isinstance(spec.head, wl.Sym) and spec.head.name == "Rule":
                    spec = spec.args[0]
                if isinstance(spec, wl.Sym):
                    by.add(spec.name)
            of = wl._collect_ast_symbols(node.args[0], ctx, set())
            if (of - by) & linked(by):
                return True
        return visit(node.head) or any(visit(a) for a in node.args)

    return any(visit(a) for a in list(step_asts) + list(eq_asts))


_DECLARED = ("positive", "negative", "nonnegative", "nonpositive", "real", "integer", "nonzero")


def _declared_excludes(symbol: Any, value: Any, assump_map: Dict[str, Dict[str, Any]]) -> bool:
    """Whether a value, a number or a formula, surely lacks what is declared of a symbol."""
    props = assump_map.get(getattr(symbol, "name", ""), {})
    return any(props.get(k) and getattr(value, f"is_{k}", None) is False for k in _DECLARED)


def _surely_leads(gap: Any, symbol: Any) -> bool:
    """Whether "gap == 0", over its denominators a polynomial in the symbol, keeps its degree at all values, so that solving it misses
    nothing. A factor of the leading coefficient may vanish only where the rest of the equation then can't hold."""
    lead = sp.Poly(sp.fraction(sp.together(gap))[0], symbol).LC()
    for factor in sp.Mul.make_args(sp.factor(lead)):
        base = factor.base if isinstance(factor, sp.Pow) and factor.exp.is_positive else factor
        if base.is_zero is False:
            continue
        if not isinstance(base, sp.Symbol):
            return False
        rest = gap.subs(base, 0)
        if sp.factor(rest).is_zero is not False and not rest.has(sp.zoo, sp.nan):
            return False
    return True


def _stated_of(symbol: Any, conditions: Sequence[Any]) -> Dict[str, Any]:
    """What conditions such as x > 0 or Element[x, Reals] declare of a symbol."""
    props: Dict[str, Any] = {}
    for c in conditions:
        if isinstance(c, sp.core.function.AppliedUndef) and c.func.__name__ == "Element" and c.args[0] == symbol:
            if str(c.args[1]) in ("Reals", "Integers"):
                props["real" if str(c.args[1]) == "Reals" else "integer"] = True
        if not isinstance(c, (sp.StrictGreaterThan, sp.GreaterThan, sp.StrictLessThan, sp.LessThan)):
            continue
        low, high = c.lts, c.gts
        strict = isinstance(c, (sp.StrictGreaterThan, sp.StrictLessThan))
        if high == symbol and low.is_number and low.is_nonnegative:
            props["positive" if strict or low.is_positive else "nonnegative"] = True
        if low == symbol and high.is_number and high.is_nonpositive:
            props["negative" if strict or high.is_negative else "nonpositive"] = True
    return props


def _under_equations(
    equations: Sequence[sp.Equality],
    assum_parts: Sequence[Any],
    lhs: Any,
    rhs: Any,
    assump_map: Dict[str, Dict[str, Any]],
    tol: Optional[float],
    ctx: wl.WLContext,
    rng: random.Random,
    deadline: float,
    name: Any = None,
    start: Any = None,
    counted: Any = (),
    holding: Any = (),
) -> Tuple[str, Dict[str, Any]]:
    """A step checked with equations, whose left side isn't a name to solve for. It is proved from them, or compared at values that
    meet every one of them and every assumption: some are drawn, and the rest follow from the equations. Where no such values are
    found it stays open. As underEquations in check.wl. With "name", the left side is a name that the equations may leave several
    values, such as the two signs of a root. With "start", a point at which the step fails and the two values there, only the signs that it
    lacks are looked for, beside those in "holding". Those in "counted" are whole numbers up to which a sum runs."""
    if not all(isinstance(x, sp.Expr) for x in (lhs, rhs)):
        return "INCONCLUSIVE", {}
    conditions = [c for c in list(equations) + list(assum_parts) if c is not sp.true and c is not True]
    if any(c is sp.false or c is False or not isinstance(c, sp.Basic) for c in conditions):
        return "INCONCLUSIVE", {}

    # A function's value or a derivative is one more quantity.
    def calls_in(exprs: Sequence[Any]) -> Set[Any]:
        # Element[x, Reals] says where a value lies, though SymPy reads it as a function.
        return {n for x in exprs for n in x.atoms(sp.core.function.AppliedUndef, sp.Derivative)
                if not (isinstance(n, sp.core.function.AppliedUndef) and n.func.__name__ == "Element")}

    def function_of(node: Any) -> Any:
        return (node.expr if isinstance(node, sp.Derivative) else node).func

    given_calls, side_calls = calls_in(conditions), calls_in([lhs, rhs])
    # What the equations say of f at x they may say of f elsewhere too, and a value of it that they don't name can't be drawn.
    named = {function_of(n) for n in given_calls if not function_of(n).__name__.startswith("__rsub_")}
    if any(function_of(n) in named for n in side_calls - given_calls):
        return "INCONCLUSIVE", {}
    def stand_in(place: int, call: Any) -> Any:
        try:
            return sp.Dummy(f"quantity {place}", **_stated_of(call, conditions))
        except Exception:
            return sp.Dummy(f"quantity {place}")

    # What is stated of a function's value holds for its stand-in.
    stands = {n: stand_in(k, n) for k, n in enumerate(sorted(given_calls | side_calls, key=str))}
    back = {v: k for k, v in stands.items()}
    assump_map = {**assump_map, **{v.name: _stated_of(k, conditions) for k, v in stands.items()}}
    conditions = [c for c in (c.xreplace(stands) for c in conditions) if c is not sp.true]
    if any(c is sp.false for c in conditions):
        return "INCONCLUSIVE", {}
    l, r = lhs.xreplace(stands), rhs.xreplace(stands)
    equal = [c for c in conditions if isinstance(c, sp.Equality)]
    other = [c for c in conditions if not isinstance(c, sp.Equality)]
    atoms = _free_vars(conditions + [l, r])
    eq_vars = _free_vars(equal)

    # Which quantities the equations give: every choice that can be solved, so that no case of them is missed by one choice.
    solutions: List[Tuple[Tuple[Any, ...], List[Dict[Any, Any]]]] = []
    complete = True
    proofs: List[List[Dict[Any, Any]]] = []
    choices = [c for k in range(min(len(equal), len(eq_vars)), 0, -1) for c in itertools.combinations(eq_vars, k)] if equal else [()]
    for choice in choices[:30]:
        if len(solutions) >= 6 or time.monotonic() > deadline:
            break
        if not choice:
            solutions.append(((), [{}]))
            continue
        try:
            found = _with_timeout(min(4.0, max(0.5, deadline - time.monotonic())), lambda: sp.solve(equal, list(choice), dict=True))
        except Exception:
            continue
        if not found or not all(set(s) == set(choice) and not any(v.free_symbols & set(choice) for v in s.values()) for s in found):
            continue
        solutions.append((choice, found))
        polynomial = all(sp.fraction(sp.together(q.lhs - q.rhs))[0].is_polynomial(*choice) for q in equal)
        complete = complete and polynomial
        # A proof needs every solution for every value of the rest: no coefficient that could vanish.
        if polynomial:
            try:
                if len(choice) == 1 and len(equal) == 1:
                    sound = _surely_leads(equal[0].lhs - equal[0].rhs, choice[0])
                else:
                    matrix, _ = sp.linear_eq_to_matrix([q.lhs - q.rhs for q in equal], list(choice))
                    minors = (matrix.extract(list(rows), list(range(len(choice)))).det()
                              for rows in itertools.combinations(range(matrix.rows), len(choice)))
                    sound = any(bool(d.is_number and d != 0) for d in itertools.islice(minors, 20))
            except Exception:
                sound = False
            if sound:
                proofs.append(found)

    def zero(diff: Any) -> bool:
        return _simplify_zero(diff, timeout_s=min(4.0, max(0.5, deadline - time.monotonic()))) is True

    # A case that the declarations rule out needs no proof.
    proofs = [[s for s in found if not any(_declared_excludes(k, v, assump_map) for k, v in s.items())] for found in proofs]
    if start is None and tol is None and (zero(l - r) or any(found and all(zero((l - r).xreplace(s)) for s in found) for found in proofs)):
        return "VERIFIED", {}
    # Values from every part of what the equations and assumptions allow, where they have cases.
    open_to_any = [v for v in atoms if v not in counted and not any(assump_map.get(v.name, {}).get(k) for k in
                                                                    ("positive", "negative", "nonnegative", "nonpositive", "real", "integer"))]
    pieces = _parts_of(conditions + [sp.Ge(c, 1) for c in counted], [v for v in atoms if v in l.free_symbols | r.free_symbols],
                       open_to_any, assump_map, rng, deadline)
    if not solutions and (pieces is None or not pieces.points):
        return "UNSOLVED", {}

    any_complex = any(x.has(sp.I) for x in conditions + [l, r])

    def fits(symbol: Any, value: Any) -> bool:
        """Whether a value has what is declared of a symbol."""
        props = assump_map.get(symbol.name, {})
        re, im = value.as_real_imag()
        real = abs(im) < sp.Float("1e-20")
        if any(props.get(k) for k in ("positive", "negative", "nonnegative", "nonpositive", "real", "integer")) and not real:
            return False
        if props.get("integer") and abs(re - sp.Integer(int(round(float(re))))) > sp.Float("1e-20"):
            return False
        return not (props.get("positive") and not re > 0 or props.get("negative") and not re < 0
                    or props.get("nonnegative") and re < 0 or props.get("nonpositive") and re > 0 or props.get("nonzero") and value == 0)

    def not_negative(value: Any) -> bool:
        re, im = value.evalf(40).as_real_imag()
        return bool(abs(im) < sp.Float("1e-20") and re >= 0)

    def hundredths(value: Any) -> Any:
        return sp.Rational(int(round(float(value) * 100)), 100)

    def meets_all(point: Dict[Any, Any]) -> bool:
        """Whether every equation and assumption is seen to hold at a point."""
        for q in equal:
            a, b = _eval_numeric(q.lhs, point, dps=50), _eval_numeric(q.rhs, point, dps=50)
            if a is None or b is None or isinstance(a, list) or isinstance(b, list):
                return False
            if not abs(a - b) <= mpmath.mpf("1e-20") * (1 + max(abs(a), abs(b))):
                return False
        return all(_claim_truth(c, point) is True for c in other)

    def also_fits(point: Dict[Any, Any]) -> bool:
        """Whether the formula gives another of the values that the equations allow the name, where it doesn't give the one drawn. The
        step is then neither proved nor wrong."""
        if name is None or l in r.free_symbols:
            return False
        moved = r.xreplace(point)
        try:
            return bool(moved.is_number and fits(l, moved.evalf(40)) and meets_all({**point, l: moved}))
        except Exception:
            return False

    def wrong_at(failure: Tuple[Dict[Any, Any], Any, Any]) -> Tuple[str, Dict[str, Any]]:
        return ("ONE_OF_SEVERAL", {}) if also_fits(failure[0]) else ("COUNTEREXAMPLE", shown(failure))

    def attempt(choice: Tuple[Any, ...], branch: Dict[Any, Any], flipped: Set[Any], turned: Set[Any],
                held: Sequence[Any], nought: Sequence[Any] = ()) -> Optional[Tuple[bool, Dict[Any, Any], Any, Any]]:
        """One point: whether the sides agree there, or None where it doesn't meet the equations or has no value, or where one of the
        quantities "held" is not a number that isn't negative, whether it was drawn or follows from the equations."""
        drawn = _draw_point([v for v in atoms if v not in choice], assump_map, rng, flipped=frozenset(flipped), turned=frozenset(turned))
        if any(v in choice for v in nought):
            return None
        point = {}
        for k, v in drawn.items():
            if k in nought:
                if not fits(k, sp.Integer(0)):
                    return None
                point[k] = sp.Integer(0)
                continue
            re, im = v.as_real_imag()
            point[k] = v if v.is_Integer else (hundredths(re) or sp.Rational(1, 100)) + sp.I * hundredths(im)
        for symbol in choice:
            value = branch[symbol].xreplace(point)
            number = value.evalf(40)
            if not number.is_number or number.has(sp.nan, sp.zoo, sp.oo, -sp.oo):
                return None
            if not any_complex and not turned and abs(number.as_real_imag()[1]) > sp.Float("1e-20") or not fits(symbol, number):
                return None
            point[symbol] = value
        return compared(point, held) or None

    def compared(point: Dict[Any, Any], held: Sequence[Any]) -> Any:
        """Whether the sides agree at a point, None where it isn't one to compare them at, or False where they have no number there."""
        if not all(not_negative(point[v]) for v in held):
            return None
        if not meets_all(point):
            return None
        lv, rv = _eval_numeric(l, point), _eval_numeric(r, point)
        ok = _compare_numeric(lv, rv, tolerance=tol)
        if ok is None:
            return None if _has_no_value([l, r], point) else False
        return ok, point, lv, rv

    # The quantities that may have either sign, and among them those whose sign or range nothing states.
    signable = [v for v in atoms if v not in counted and not any(assump_map.get(v.name, {}).get(k)
                                            for k in ("positive", "negative", "nonnegative", "nonpositive"))]
    bounded = set().union(*[c.free_symbols for c in other
                            if isinstance(c, sp.core.relational.Relational) and not isinstance(c, sp.Unequality)])
    unstated = [v for v in signable if v not in bounded]
    negatives = False
    drawn_ones, missed = 0, pieces is not None and not pieces.all
    # How many of the points that agreed in the last test have all the held quantities above zero.
    inner = 0

    def inside(point: Dict[Any, Any], held: Sequence[Any]) -> bool:
        return all(point[v].evalf(20).as_real_imag()[0] > 0 for v in held)

    def test(held: Sequence[Any], turned: Sequence[Any]) -> Tuple[int, Optional[Tuple[Dict[Any, Any], Any, Any]]]:
        """How many points agreed, and the first that didn't or None. The held quantities are kept from being negative, the turned
        ones take complex values, and the rest take either sign where they may have it."""
        nonlocal negatives, drawn_ones, missed, inner
        inner = 0
        flips = [v for v in signable if v not in held and v not in turned]
        agreed = 0
        several: List[Tuple[Dict[Any, Any], Any, Any]] = []
        until = min(deadline, time.monotonic() + 6.0)
        for tries in range(40 * len(solutions)):
            if agreed >= 8 and tries >= 4 + 2 * len(flips) or len(several) >= 12 or time.monotonic() > until:
                break
            flipped = ([] if tries == 0 else [flips[tries - 1]] if tries <= len(flips)
                       else rng.sample(flips, rng.randint(0, len(flips))))
            choice, branches = solutions[tries % len(solutions)]
            for branch in branches:
                try:
                    got = _with_timeout(2.0, lambda: attempt(choice, branch, set(flipped), set(turned), held))
                except Exception:
                    got = None
                if got is None:
                    continue
                if got[0]:
                    agreed += 1
                    inner += inside(got[1], held)
                    negatives = negatives or any(got[1][v].evalf(20).as_real_imag()[0] < 0 for v in signable)
                elif also_fits(got[1]):
                    several.append((got[1], got[2], got[3]))
                else:
                    return agreed, (got[1], got[2], got[3])
        drawn_ones += agreed
        if pieces is not None:
            until = min(deadline, time.monotonic() + 6.0)
            for point in pieces.turned if turned else pieces.points + pieces.far:
                got = False
                if time.monotonic() < until:
                    try:
                        got = _with_timeout(2.0, lambda: compared(point, held), default=False)
                    except Exception:
                        got = False
                if got is False:
                    missed = True
                elif got is not None and got[0]:
                    agreed += 1
                    inner += inside(point, held)
                    negatives = negatives or any(point[v].evalf(20).as_real_imag()[0] < 0 for v in signable if v in point)
                elif got is not None and also_fits(point):
                    several.append((point, got[2], got[3]))
                elif got is not None:
                    return agreed, (point, got[2], got[3])
        return agreed, several[0] if several else None

    def shown(failure: Tuple[Dict[Any, Any], Any, Any]) -> Dict[str, Any]:
        point, lv, rv = failure
        values = {back.get(k, k): v for k, v in point.items()}
        sides = lhs.free_symbols | rhs.free_symbols
        at = ", ".join(f"{ctx.format_display(k)} = {_format_mp(_eval_numeric(v, {}))}" for k, v in values.items()
                       if (k in side_calls) or (k in sides and k not in stands))
        return {"at": at, **_format_pair(lv, rv)}

    def conditional(failure: Tuple[Dict[Any, Any], Any, Any], display: str, tex: str, proved: bool) -> Tuple[str, Dict[str, Any]]:
        return "CONDITIONAL", {**shown(failure), "condition": display, "conditionTeX": tex, "conditionProved": proved}

    def holds_at(zeros: Sequence[Any], held: Sequence[Any]) -> bool:
        """Whether the step is seen to hold where these are zero, and never seen to fail there."""
        seen: List[bool] = []
        until = min(deadline, time.monotonic() + 3.0)
        for _ in range(12):
            for choice, branches in solutions:
                for branch in branches:
                    if time.monotonic() > until:
                        return False
                    try:
                        got = _with_timeout(1.0, lambda: attempt(choice, branch, set(), set(), held, zeros))
                    except Exception:
                        got = None
                    if got is not None:
                        seen.append(got[0])
        return len(seen) >= 2 and all(seen)

    def proved_for(held: Sequence[Any], strict: Sequence[Any]) -> bool:
        """Whether the sides are the same for every value of those signs: put in what the equations give for other quantities."""
        if tol is not None:
            return False
        signed = {v: sp.Symbol(v.name, positive=True) if v in strict else sp.Symbol(v.name, nonnegative=True) for v in held}
        try:
            if zero((l - r).xreplace(signed)):
                return True
            return any(found and not any(set(s) & set(held) for s in found) and all(zero((l - r).xreplace(s).xreplace(signed)) for s in found)
                       for found in proofs)
        except Exception:
            return False

    def signs(failure: Tuple[Dict[Any, Any], Any, Any]) -> Tuple[str, Dict[str, Any]]:
        """The fewest quantities of unstated sign that, kept from being negative, leave the step holding: added from where it fails,
        then dropped again where it holds without them, those that the right side doesn't name first."""
        held: List[Any] = [stands.get(v, v) for v in holding]
        last = failure
        while True:
            blamed = [v for v in unstated if v not in held and not not_negative(last[0][v])]
            if not blamed:
                return wrong_at(last)
            held = held + blamed
            agreed, found = test(held, [])
            if found is None:
                break
            last = found
        # Where no values at all have those signs, or only some with zeros among them, the step doesn't hold with them. Too few to tell
        # by leaves it open.
        if inner == 0:
            return wrong_at(failure)
        if agreed < 4:
            return "INCONCLUSIVE", {}
        for q in sorted(held, key=lambda v: v in r.free_symbols):
            if len(held) > 1 and not holding:
                fewer = [v for v in held if v != q]
                agreed, found = test(fewer, [])
                if found is None and agreed >= 4 and inner:
                    held = fewer
        held.sort(key=lambda v: (v not in r.free_symbols, str(back.get(v, v))))
        # Zero is allowed only where the step is seen to hold at it.
        strict = [v for v in held if not holds_at([v], held)]
        if not strict and len(held) > 1 and not holds_at(held, held):
            strict = held
        parts = [(sp.Gt if v in strict else sp.Ge)(back.get(v, v), 0, evaluate=False) for v in held]
        condition = sp.And(*parts, evaluate=False) if len(parts) > 1 else parts[0]
        tag, extra = conditional(failure, ctx.format_display(condition), ctx.format_latex(condition), proved_for(held, strict))
        return tag, {**extra, "_held": held}

    # A failure with every unstated sign positive is the step's own.
    _, failed = test(unstated, [])
    if failed is not None:
        return wrong_at(failed)
    if start is not None:
        return signs(({stands.get(k, k): v for k, v in start[0].items()}, start[1], start[2]))
    count, failed = test([], [])
    if failed is not None:
        return signs(failed)
    # Complex values for what has no domain stated: a mismatch there means that it is taken to be real.
    open_to_any = [v for v in unstated if v in open_to_any]
    if open_to_any:
        turned, failed = test([], open_to_any)
        if failed is not None:
            if not count:
                return wrong_at(failed)
            named = [back.get(v, v) for v in open_to_any]
            return conditional(failed, ", ".join(f"Element[{ctx.format_display(v)}, Reals]" for v in named),
                               ", ".join(rf"{ctx.format_latex(v)} \in \mathbb{{R}}" for v in named), False)
        count += turned
        if not drawn_ones and not turned:
            count = 0
    # Where solving may have left solutions out, or a part was not reached, agreement shows nothing.
    if (complete if pieces is None else pieces.all) and not missed and count:
        # What the equations keep from being negative was not left out.
        either = [v for v in signable if not any(v in choice and all(b[v].is_nonnegative for b in branches) for choice, branches in solutions)]
        return "NUMERIC_OK", {"points": count, "only": "positive" if either and not negatives else ""}
    return "INCONCLUSIVE", {}


def _slopes_by_term(ast: Any, facts: Sequence[Any] = ()) -> bool:
    """Whether a derivative by one term, x[j], is taken of others, x[i]. SymPy takes them for unrelated, though i may be j."""
    if isinstance(ast, wl.Lst):
        return any(_slopes_by_term(x, facts) for x in ast.items)
    if not isinstance(ast, wl.Call):
        return False

    def apart(x: Any, y: Any) -> bool:
        return isinstance(x, wl.Num) and isinstance(y, wl.Num) and x != y or any(
            isinstance(f, wl.Call) and f.head == wl.Sym("Unequal") and list(f.args) in ([x, y], [y, x]) for f in facts)

    def others(node: Any, term: Any) -> bool:
        if isinstance(node, wl.Lst):
            return any(others(x, term) for x in node.items)
        if not isinstance(node, wl.Call):
            return False
        same = node.head == term.head and len(node.args) == len(term.args) and node != term
        if same and not any(apart(x, y) for x, y in zip(node.args, term.args)):
            named = isinstance(term.head, wl.Sym) and term.head.name == "Subscript"
            if not named or node.args[0] == term.args[0]:
                return True
        return others(node.head, term) or any(others(x, term) for x in node.args)

    if isinstance(ast.head, wl.Sym) and ast.head.name == "D" and len(ast.args) > 1:
        for by in ast.args[1:]:
            by = by.items[0] if isinstance(by, wl.Lst) and by.items else by
            if isinstance(by, wl.Call) and others(ast.args[0], by):
                return True
    return _slopes_by_term(ast.head, facts) or any(_slopes_by_term(x, facts) for x in ast.args)


def _is_plain_symbol(expr: Any) -> bool:
    return isinstance(expr, sp.Symbol)


def _is_domain_symbol(sym: sp.Symbol) -> bool:
    return sym.name in wl.DOMAIN_NAMES


def _free_vars(exprs: Sequence[Any]) -> List[sp.Symbol]:
    seen: Dict[str, sp.Symbol] = {}
    for e in exprs:
        if isinstance(e, (list, tuple)):
            for v in _free_vars(e):
                seen.setdefault(v.name, v)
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

    def number(ast: Any) -> Any:
        try:
            value = ctx.to_sympy(ast, evaluate=True)
            return value if value.is_number and value.is_real else None
        except Exception:
            return None

    def between(low: Any, strict: bool, high: Any) -> None:
        """low < high. Names on either side of it are real, and one has a sign where a number on the other settles it."""
        if (one := sym_key(low)) and (other := sym_key(high)):
            mark(one, real=True)
            mark(other, real=True)
        if (k := sym_key(high)) and (bound := number(low)) is not None:
            mark(k, real=True)
            if bound.is_nonnegative:
                mark(k, **{"positive" if strict or bound.is_positive else "nonnegative": True})
        if (k := sym_key(low)) and (bound := number(high)) is not None:
            mark(k, real=True)
            if bound.is_nonpositive:
                mark(k, **{"negative" if strict or bound.is_negative else "nonpositive": True})

    def visit(ast: Any) -> None:
        if not isinstance(ast, wl.Call) or not isinstance(ast.head, wl.Sym):
            return
        h = ast.head.name
        if h == "And":
            for a in ast.args:
                visit(a)
            return
        sides = list(ast.args)
        if h in ("Less", "LessEqual", "Greater", "GreaterEqual"):
            sides = [x for a in ast.args for x in (a, wl.Sym(h))][:-1]
        if h in ("Less", "LessEqual", "Greater", "GreaterEqual", "Inequality"):
            for a, op, b in zip(sides[::2], sides[1::2], sides[2::2]):
                if isinstance(op, wl.Sym) and op.name in ("Less", "LessEqual"):
                    between(a, op.name == "Less", b)
                elif isinstance(op, wl.Sym) and op.name in ("Greater", "GreaterEqual"):
                    between(b, op.name == "Greater", a)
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

    # The point goes in as fractions: as decimals of 20 digits, Cosh[20] - Sinh[20] would already come out wrong.
    try:
        subbed = expr.subs({k: _as_fractions(v) for k, v in subs.items()}) if hasattr(expr, "subs") else expr
    except (TypeError, ValueError):
        return None  # A step, a delta function or a comparison has no value at a complex number.
    # The slope of a function known only by name is no number, and SymPy takes seconds to find that out.
    if hasattr(subbed, "atoms") and any(d.atoms(sp.core.function.AppliedUndef) for d in subbed.atoms(sp.Derivative)):
        return None
    with mpmath.workdps(dps):
        try:
            return _mp_eval(subbed)
        except Exception:
            # An integral or a sum counts only where its value could be confirmed.
            if hasattr(subbed, "atoms") and subbed.atoms(sp.Integral, sp.Sum, sp.Product):
                return None
            try:
                val = complex(subbed.evalf(dps))
                if abs(val.imag) <= 1e-18 * (abs(val.real) + 1.0):
                    return mpmath.mpf(val.real)
                return mpmath.mpc(val.real, val.imag)
            except Exception:
                return None


def _as_fractions(value: Any) -> Any:
    if not hasattr(value, "atoms"):
        return value
    return value.xreplace({f: sp.Rational(f) for f in value.atoms(sp.Float)})


def _known_part(value: Any) -> str:
    """A part of a value to 35 digits. What is left without a digit to rely on, after 400 were carried, is zero."""
    if isinstance(value, sp.Float) and value._prec < 30:
        return "0"
    return str(value.evalf(35))


def _term_size(expr: Any, point: Dict[sp.Symbol, Any]) -> Any:
    """What a side is made of before its terms cancel, which is what numerical integrals and sums are off by a little of."""
    total = mpmath.mpf(0)
    for term in sp.Add.make_args(sp.expand_mul(expr)):
        value = _eval_numeric(term, point)
        if value is None:
            return mpmath.mpf(0)
        total += abs(value)
    return total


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
            return _integral_value(fn_expr, var, a_val, b_val)
        if len(limits) == 2 and all(len(l) == 3 for l in limits):
            (v1, a1, b1), (v2, a2, b2) = limits
            fast = sp.lambdify((v1, v2), fn_expr, modules=["mpmath"])
            first, second = [_mp_limit(a1), _mp_limit(b1)], [_mp_limit(a2), _mp_limit(b2)]
            with mpmath.workdps(18):
                one = mpmath.quad(fast, first, second)
                two = mpmath.quad(fast, _cut(*first), _cut(*second))
                return _clean_mp(two) if _confirmed(one, two) else None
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
            lo, hi = _mp_limit(a), _mp_limit(b)
            # nsum continues a sum such as that of 2^n to a value that it does not have.
            if _runs_away(fast, lo, hi, True):
                return None
            one = mpmath.nsum(fast, [lo, hi])
            # Summed again in two parts: an extrapolation that went wrong gives something else.
            if mpmath.isinf(lo):
                cut = 0 if mpmath.isinf(hi) else hi - 7
                two = mpmath.nsum(fast, [lo, cut]) + mpmath.nsum(fast, [cut + 1, hi])
            else:
                two = mpmath.fsum(fast(lo + k) for k in range(7)) + mpmath.nsum(fast, [lo + 7, hi])
            return _clean_mp(two) if _confirmed(one, two) else None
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
        val = expr.evalf(35, maxn=400)
        if val.has(sp.oo, sp.zoo, sp.nan, -sp.oo):
            return None
        re_v, im_v = val.as_real_imag()
        re_s, im_s = _known_part(re_v), _known_part(im_v)
        re_m = mpmath.mpf(re_s)
        im_m = mpmath.mpf(im_s)
        if abs(im_m) <= mpmath.mpf("1e-22") * (abs(re_m) + 1):
            return re_m
        return mpmath.mpc(re_m, im_m)
    return None


def _runs_away(fast: Any, lo: Any, hi: Any, whole: bool) -> bool:
    """Whether the terms of an endless sum, or what stands under an integral to infinity, are seen not to become small far out, or only as
    slowly as 1/n or 1/(n log n) with one sign. Then there is no value, whatever the first terms are continued to."""
    def as_slow(sizes: Sequence[Any]) -> bool:
        """Whether sizes at places twice as far each time shrink no faster than 1/n, which halves."""
        return all(b >= a * mpmath.mpf("0.4999") for a, b in zip(sizes, sizes[1:])) and (sizes[2] >= sizes[1] * mpmath.mpf("0.95") or abs(sizes[2] / sizes[1] - sizes[1] / sizes[0]) < 0.01)

    def condensed(term: Any, most: Any, depth: int = 2) -> bool:
        """Terms f(n) that fall have a sum only if 2^k f(2^k) has one, by Cauchy. That of 1/(n log n) is 1/(k log 2), which is told at once
        far out, where 1/(k - 5) is as good as 1/k. The way there is gone in steps and given up where these fall much faster: a power
        farther out would be a number too large to be written. They can not grow either, or be above `most`, which is n f(n) nearer by.
        Then the digits did not suffice."""
        def twice(k: Any) -> Any:
            return mpmath.mpf(2) ** k * term(mpmath.mpf(2) ** k)
        found = [most]
        for power in range(6, 18):
            value = twice(mpmath.mpf(2 ** power))
            if not mpmath.isfinite(value) or mpmath.im(value) != 0 or not 0 < mpmath.re(value) <= found[-1] or len(found) > 1 and value < found[-1] * mpmath.mpf("0.4"):
                return False
            found.append(mpmath.re(value))
        return as_slow(found[-3:]) or depth > 1 and condensed(twice, 2 ** 17 * found[-1], depth - 1)

    for end, start, way in ((hi, lo, 1), (lo, hi, -1)):
        if not mpmath.isinf(end):
            continue
        start = mpmath.mpf(0) if mpmath.isinf(start) else mpmath.mpf(mpmath.re(start))
        steps = (0, 1, 2, 3) if whole else (0, mpmath.mpf("0.37"), mpmath.mpf("1.13"), mpmath.mpf("2.41"), mpmath.mpf("3.77"))
        try:
            seen = [[fast(start + way * (n + k)) for k in steps] for n in (500, 1000, 2000)]
            sizes = [max(abs(v) for v in part) for part in seen]
        except Exception:
            continue
        if not all(mpmath.isfinite(v) for v in sizes) or sizes[2] <= mpmath.mpf("1e-30"):
            continue
        values = [v for part in seen for v in part]
        one_sign = all(abs(mpmath.im(v)) <= abs(v) * mpmath.mpf("1e-15") for v in values) and (all(mpmath.re(v) > 0 for v in values) or all(mpmath.re(v) < 0 for v in values))
        if one_sign and as_slow(sizes):
            return True
        near = [abs(v) for v in values]
        if one_sign and all(b <= a for a, b in zip(near, near[1:])) and all(a * mpmath.mpf("0.4") <= b < a / 2 for a, b in zip(sizes, sizes[1:])):
            sign = 1 if mpmath.re(values[0]) > 0 else -1
            try:
                if condensed(lambda n: sign * fast(start + way * n), 2000 * sizes[2]):
                    return True
            except Exception:
                pass
        grows = all(b >= a * mpmath.mpf("0.95") for a, b in zip(sizes, sizes[1:])) and sizes[2] > mpmath.mpf("1e-8")
        # An integral over a wave that does not become smaller can still settle, as that of Cos[t^2] does. Not so under one that grows as 2^t.
        if grows and (whole or sizes[2] / sizes[1] > 100 * sizes[1] / sizes[0]):
            return True
    return False


def _endless(sides: Sequence[Any], assum_parts: Sequence[Any], assump_map: Dict[str, Dict[str, Any]], rng: random.Random) -> Optional[Dict[str, Any]]:
    """Whether the endless sums and integrals of a step have a value where the context allows it: None where nothing speaks against it,
    "all" where they have none at any point tried, "some" where they have none at some, with a condition that tells these apart if one was found."""
    found: List[Tuple[Any, List[Tuple[Dict[Any, Any], bool]]]] = []
    for op in _atoms_of(list(sides), sp.Sum, sp.Integral):
        if len(op.limits) != 1 or len(op.limits[0]) != 3 or not any(e in (sp.oo, -sp.oo) for e in op.limits[0][1:]) \
                or op.function.atoms(sp.Sum, sp.Integral, sp.Product, sp.Limit, sp.Derivative, sp.core.function.AppliedUndef, sp.DiracDelta, sp.MatrixBase):
            continue
        var, a, b = op.limits[0]
        around = [o for o in _atoms_of(list(sides), sp.Sum, sp.Integral, sp.Product) if o != op and op in o.atoms(type(op))]
        bound = {lim[0]: (type(o), lim) for o in around for lim in o.limits}
        if any(kind is sp.Integral for v, (kind, _) in bound.items() if v in op.free_symbols):
            continue
        free = sorted(_free_vars([op] + list(assum_parts)), key=str)
        seen: List[Tuple[Dict[Any, Any], bool]] = []
        until = time.monotonic() + 3.0
        for k in range(400):
            if len(seen) >= (24 if op.free_symbols else 1) or time.monotonic() > until:
                break
            point = _draw_point(free, assump_map, rng, flipped=frozenset(v for v in free if not any(assump_map.get(v.name, {}).get(p) for p in ("positive", "nonnegative")) and rng.random() < 0.5))
            if any(_eval_pred(p, point) is not True for p in assum_parts):
                continue
            put = {v: _as_fractions(x) for v, x in point.items()}
            try:
                with mpmath.workdps(20):
                    body, lo, hi = op.function.subs(put), _mp_limit(a.subs(put)), _mp_limit(b.subs(put))
                    if body.free_symbols - {var} or lo is None or hi is None:
                        break
                    seen.append((point, _runs_away(sp.lambdify(var, body, modules=["mpmath"]), lo, hi, isinstance(op, sp.Sum))))
            except Exception:
                break
        if any(gone for _, gone in seen):
            found.append((op, seen))
    if not found:
        return None
    if any(all(gone for _, gone in seen) for _, seen in found):
        return {"kind": "all"}
    conditions = []
    for op, seen in found:
        tried: List[Any] = []
        worked = _with_timeout(2.0, lambda op=op: op.doit())
        if isinstance(worked, sp.Expr):
            tried += [c for piece in worked.atoms(sp.Piecewise) for _, c in piece.args[:1] if c is not sp.true and not c.has(sp.arg) and c.count_ops() <= 8]
        for v in sorted(op.free_symbols, key=str):
            tried += [sp.Lt(v, 0), sp.Gt(v, 0), sp.Lt(sp.Abs(v), 1), sp.Gt(sp.Abs(v), 1), sp.Gt(v, 1), sp.Lt(v, -1), sp.Lt(v, 1)]
        told = next((c for c in tried if len(seen) >= 12 and all(_eval_pred(c, point) is (not gone) for point, gone in seen)), None)
        if told is None:
            return {"kind": "some"}
        if told not in conditions:
            conditions.append(told)
    return {"kind": "some", "condition": conditions}


_NO_VALUE_SOMEWHERE = "An infinite sum or integral in this step has no finite value for some values that the context allows, and Quod could not tell for which it has one."


def _with_endless(answer: Dict[str, Any]) -> Dict[str, Any]:
    """An answer once it is known where the endless sums and integrals have a value."""
    told = answer.pop("_endless", None)
    tag = answer.get("tag")
    if told is None or tag not in {"VERIFIED", "NUMERIC_OK", "UNSURE_ASSUMPTIONS", "HOLDS_IF", "FAILS_AT", "INCONCLUSIVE"} | _FAILING:
        return answer
    passed = tag in ("VERIFIED", "NUMERIC_OK", "UNSURE_ASSUMPTIONS")
    if told["kind"] != "all" and not passed:
        return answer
    out = {k: v for k, v in answer.items() if k not in ("points", "only", "domainKind", "sizes", "sizesTeX", "at", "leftValue", "rightValue", "relation", "factor", "factorTeX",
                                                       "offsetTeX", "condition", "conditionTeX", "conditionProved", "reason", "evidence", "namesTeX", "withTeX")}
    out.update({"statement": "", "decided": "", "asWritten": False, "evaluated": "", "evaluatedResult": ""})
    if told["kind"] == "all":
        out["tag"] = "UNDEFINED"
    elif told.get("condition") and tag != "UNSURE_ASSUMPTIONS":
        out.update({"tag": "HOLDS_IF", "condition": told["condition"], "conditionTeX": told["conditionTeX"], "conditionProved": False})
    else:
        out.update({"tag": "INCONCLUSIVE", "reason": _NO_VALUE_SOMEWHERE})
    return out


def _confirmed(one: Any, two: Any) -> bool:
    """Whether two ways of working out the same number agree well beyond what two sides are compared to."""
    return bool(mpmath.isfinite(one) and mpmath.isfinite(two) and abs(one - two) <= mpmath.mpf("1e-11") * abs(two))


def _cut(a: Any, b: Any) -> List[Any]:
    """The same range in parts, so that an integral over it is worked out from other points."""
    if mpmath.isinf(a) and mpmath.isinf(b):
        return [a, mpmath.mpf("-1.37"), mpmath.mpf("1.91"), b]
    if mpmath.isinf(b):
        return [a, a + mpmath.mpf("1.73"), b]
    if mpmath.isinf(a):
        return [a, b - mpmath.mpf("1.73"), b]
    return [a, a + mpmath.mpf("0.37") * (b - a), b]


def _integral_value(fn_expr: Any, var: Any, a: Any, b: Any) -> Any:
    """An integral's value, or None unless a second way confirms it. One over endless oscillations comes out of the usual method off
    by more than its own size, with nothing to show for it, so a value from one way alone could fail a step that holds."""
    def slowly(t: Any) -> Any:
        v = _mp_eval(fn_expr.subs(var, sp.Float(str(mpmath.re(t)), 35) if isinstance(t, mpmath.mpf) else t))
        if v is None:
            raise ValueError("non-finite integrand")
        return v

    with mpmath.workdps(22):
        fast = slowly
        try:
            fast = sp.lambdify(var, fn_expr, modules=["mpmath"])
            one, two = mpmath.quad(fast, [a, b]), mpmath.quad(fast, _cut(a, b))
        except Exception:
            fast = slowly
            one, two = mpmath.quad(fast, [a, b]), mpmath.quad(fast, _cut(a, b))
        if _confirmed(one, two):
            return _clean_mp(two)
        if mpmath.isfinite(one) and mpmath.isfinite(two):
            # Parts that cancel to nothing never agree in proportion to what is left.
            whole = mpmath.quad(lambda t: abs(fast(t)), _cut(a, b))
            if mpmath.isfinite(whole) and max(abs(one), abs(two)) <= mpmath.mpf("1e-17") * whole:
                return mpmath.mpf(0)
        if not (mpmath.isinf(a) or mpmath.isinf(b)):
            return None
        return _oscillating_value(fn_expr, var, a, b)


def _oscillating_value(fn_expr: Any, var: Any, a: Any, b: Any) -> Any:
    """An integral to infinity over one steady oscillation, added up from zero to zero."""
    t = sp.Dummy("t", real=True)
    body = fn_expr.subs(var, t)
    total = mpmath.mpc(0)
    for part, unit in zip(body.as_real_imag() if body.has(sp.I) else (body, sp.Integer(0)), (1, 1j)):
        if part == 0:
            continue
        pace = set()
        for wave in part.atoms(sp.sin, sp.cos):
            if wave.has(t):
                slope = sp.diff(wave.args[0], t)
                if slope.has(t):
                    return None
                pace.add(abs(_mp_eval(slope)))
        if not pace or max(pace) - min(pace) > mpmath.mpf("1e-15") * max(pace):
            return None
        omega, f = max(pace), sp.lambdify(t, part, modules=["mpmath"])
        one, two = mpmath.quadosc(f, [a, b], omega=omega), mpmath.quadosc(f, [a, b], omega=omega / 2)
        if not _confirmed(one, two):
            return None
        total += unit * one
    return _clean_mp(total)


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


def _format_mp(val: Any, digits: int = 6) -> str:
    if isinstance(val, list):
        return "[" + ", ".join(_format_mp(v, digits) for v in val) + "]"
    if isinstance(val, mpmath.mpf):
        return mpmath.nstr(val, digits)
    if isinstance(val, mpmath.mpc):
        r, im = mpmath.re(val), mpmath.im(val)
        if abs(im) < mpmath.mpf("1e-12") * (abs(r) + 1):
            return mpmath.nstr(r, digits)
        sign = "+" if im >= 0 else "-"
        return f"{mpmath.nstr(r, digits)} {sign} {mpmath.nstr(abs(im), digits)}*I"
    return str(val)


def _format_pair(left: Any, right: Any) -> Dict[str, str]:
    """Two values that differ, with as many digits as it takes to see it."""
    for digits in (6, 12, 20, 30):
        shown = {"leftValue": _format_mp(left, digits), "rightValue": _format_mp(right, digits)}
        if shown["leftValue"] != shown["rightValue"]:
            break
    return shown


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
    if isinstance(pred, sp.Implies):
        when = _eval_pred(pred.args[0], point)
        return True if when is False else _eval_pred(pred.args[1], point) if when else None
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

    # One sum over an unknown function that nothing else speaks of can be given the value it is said to have.
    totals = {t for p in parts if hasattr(p, "atoms") for t in p.atoms(sp.Sum, sp.Product) if t.atoms(sp.core.function.AppliedUndef)}
    if len(totals) == 1:
        total = next(iter(totals))
        named = {f.func for f in total.atoms(sp.core.function.AppliedUndef)}
        rest = [p for p in parts if not (isinstance(p, sp.Equality) and (p.lhs == total and p.rhs.is_number or p.rhs == total and p.lhs.is_number))]
        if len(rest) == len(parts) - 1 and not any(f.func in named for p in rest if hasattr(p, "atoms") for f in p.atoms(sp.core.function.AppliedUndef)):
            state, trusted = _check_assumptions_consistency(rest, rng, assump_map)
            return state, list(parts) if state == "fine" else trusted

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
    # No drawn values settle a fact about the slope of an unnamed function.
    slopes = any(d.atoms(sp.core.function.AppliedUndef) for p in parts if hasattr(p, "atoms") for d in p.atoms(sp.Derivative))
    for _ in range(0 if slopes else 60):
        pt = _draw_point(vars_list, assump_map, rng)
        if all(_eval_pred(p, pt) is True for p in parts):
            return "fine", list(parts)
    # An equation such as |u|^2 + |v|^2 == 1 is not met by chance.
    if not slopes and any(isinstance(p, sp.Equality) for p in parts) and _points_on(parts, vars_list, assump_map, rng, until=time.monotonic() + 2.0):
        return "fine", list(parts)

    # Functions that are constant are the simplest that could meet what is said.
    funcs = sorted({f.func for p in parts if hasattr(p, "atoms") for f in p.atoms(sp.core.function.AppliedUndef) if f.func.__name__ not in ("Element", "ForAll")}, key=str)
    if funcs:
        for values in itertools.product((1, 0, 2, -1), repeat=len(funcs)) if len(funcs) <= 3 else [(v,) * len(funcs) for v in (1, 0, 2, -1)]:
            table = dict(zip(funcs, map(sp.Integer, values)))
            try:
                flat = [p.args[1] if isinstance(p, sp.core.function.AppliedUndef) and p.func.__name__ == "ForAll" and len(p.args) == 2 else p for p in parts]
                flat = [p.replace(lambda n: isinstance(n, sp.core.function.AppliedUndef) and n.func in table, lambda n: table[n.func]).doit() for p in flat]
            except Exception:
                continue
            for _ in range(5):
                pt = _draw_point(vars_list, assump_map, rng)
                if all(p is sp.true or p is not sp.false and _eval_pred(p, pt) is True for p in flat):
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
            if v in flipped or props.get("negative") or props.get("nonpositive"):
                val = -val
            point[v] = sp.Integer(val)
            continue
        bucket = rng.choices([(0.35, 4.65), (0.02, 0.98), (4.0, 20.0)], weights=[2, 1, 1])[0]
        mag = rng.uniform(bucket[0], bucket[1])
        if v in turned:
            ang = rng.uniform(-math.pi, math.pi)
            point[v] = sp.Float(mag * math.cos(ang), 20) + sp.I * sp.Float(mag * math.sin(ang), 20)
        elif v in flipped or props.get("negative") or props.get("nonpositive"):
            point[v] = sp.Float(-mag, 20)
        else:
            point[v] = sp.Float(mag, 20)
    return point


def _points_on(parts: Sequence[Any], vars_list: Sequence[sp.Symbol], assump_map: Dict[str, Dict[str, Any]], rng: random.Random,
               wanted: int = 1, until: float = math.inf) -> List[Dict[sp.Symbol, Any]]:
    """Points at which everything in `parts` is seen to hold, equations among them, which random values never meet. Each starts at
    random and is moved onto the equations by Newton's method. Symbols that nothing says are real get complex values."""
    if np is None:
        return []
    equations = [p.lhs - p.rhs for p in parts if isinstance(p, sp.Equality)]
    names = [v for v in vars_list if not assump_map.get(v.name, {}).get("integer")]
    whole = [v for v in vars_list if v not in names]
    kinds = ("real", "positive", "negative", "nonnegative", "nonpositive", "rational")
    is_real = [any(assump_map.get(v.name, {}).get(k) for k in kinds) for v in names]
    try:
        residual = sp.lambdify(names + whole, equations, modules=["numpy"]) if equations else None
    except Exception:
        return []

    def values(x: Any) -> List[complex]:
        out, k = [], 0
        for r in is_real:
            out.append(float(x[k]) if r else complex(x[k], x[k + 1]))
            k += 1 if r else 2
        return out

    found: List[Dict[sp.Symbol, Any]] = []
    for _ in range(12 * wanted):
        if len(found) >= wanted or time.monotonic() > until:
            break
        start = _draw_point(vars_list, assump_map, rng, turned=frozenset(v for v, r in zip(names, is_real) if not r))
        fixed = [int(start[v]) for v in whole]
        x = np.array([part for v, r in zip(names, is_real) for part in ([float(start[v])] if r else [float(sp.re(start[v])), float(sp.im(start[v]))])], dtype=float)
        if residual is not None:
            def off(y: Any) -> Any:
                told = np.array([complex(e) for e in residual(*values(y), *fixed)])
                return np.concatenate([told.real, told.imag])
            try:
                with np.errstate(all="ignore"):
                    for _ in range(40):
                        now = off(x)
                        if not np.all(np.isfinite(now)) or np.max(np.abs(now)) < 1e-14:
                            break
                        slope = np.column_stack([(off(x + step) - off(x - step)) / 2e-6 for step in 1e-6 * np.eye(len(x))]) if len(x) else np.zeros((len(now), 0))
                        x = x - np.linalg.lstsq(slope, now, rcond=1e-10)[0]
            except Exception:
                return found
        if not np.all(np.isfinite(x)):
            continue
        point = {v: sp.Float(c, 20) if r else sp.Float(c.real, 20) + sp.I * sp.Float(c.imag, 20) for v, r, c in zip(names, is_real, values(x))}
        point.update({v: start[v] for v in whole})
        if not any(_declared_excludes(k, v, assump_map) for k, v in point.items()) and all(_eval_pred(p, point) is True for p in parts):
            found.append(point)
    return found


def _far_points(
    exprs: Sequence[Any],
    vars_list: Sequence[sp.Symbol],
    assump_map: Dict[str, Dict[str, Any]],
    rng: random.Random,
    flipped: Set[sp.Symbol] = frozenset(),
):
    """Large values, and values past the numbers written in the step: the random points are small, and a claim can hold there
    and fail further out, as |x - 30| == 30 - x does."""
    written: List[int] = []
    for e in exprs:
        for a in getattr(e, "atoms", lambda *_: ())(sp.Rational):
            size = abs(a)
            if 4 < size < 10**5 and size not in written:
                written.append(size)
    values = [sp.Integer(37), sp.Integer(413)]
    for size in sorted(written)[:4]:
        values += [size + sp.Rational(7, 10), size * sp.Rational(3, 2) + sp.Rational(1, 10)]
    groups = [list(vars_list)] + ([[v] for v in vars_list] if len(vars_list) > 1 else [])
    for value in values:
        for group in groups:
            point = _draw_point(vars_list, assump_map, rng, flipped=flipped)
            for v in group:
                props = assump_map.get(v.name, {})
                large = sp.ceiling(value) if props.get("integer") else value
                point[v] = -large if v in flipped or props.get("negative") or props.get("nonpositive") else large
            yield point


_PLAIN = (sp.Add, sp.Mul, sp.Pow, sp.exp, sp.log, sp.sin, sp.cos, sp.tan, sp.sinh, sp.cosh, sp.tanh, sp.Abs, sp.conjugate, sp.re, sp.im)


@functools.lru_cache(maxsize=64)
def _at_once(entries: Tuple[Any, ...]) -> Optional[Tuple[List[sp.Symbol], Any]]:
    """The entries of a matrix as one function of their symbols, with what they share worked out once. None where one has more than
    plain functions in it, whose values need more care."""
    nodes = [n for e in entries for n in sp.preorder_traversal(e)]
    if any(n.args and not isinstance(n, _PLAIN) for n in nodes) or any(n.has(sp.nan, sp.zoo, sp.oo) for n in entries):
        return None
    names = sorted({n for n in nodes if isinstance(n, sp.Symbol)}, key=str)
    return names, sp.lambdify(names, list(entries), modules=["mpmath"], cse=True)


def _table_value(expr: Any, point: Dict[sp.Symbol, Any]) -> Any:
    """The values of a matrix's entries, worked out together with 60 digits and with 90. None where the two do not agree."""
    rows = [[expr[r, c] for c in range(expr.cols)] for r in range(expr.rows)] if isinstance(expr, sp.MatrixBase) else expr
    if not isinstance(rows, list) or not all(isinstance(row, list) and all(isinstance(e, sp.Expr) for e in row) for row in rows):
        return None
    try:
        made = _at_once(tuple(e for row in rows for e in row))
        if made is None:
            return None
        names, work = made
        values = []
        for digits in (60, 90):
            with mpmath.workdps(digits):
                at = []
                for n in names:
                    real, imag = _as_fractions(sp.sympify(point[n])).as_real_imag()
                    if not (real.is_Rational and imag.is_Rational):
                        return None
                    real, imag = mpmath.mpf(real.p) / real.q, mpmath.mpf(imag.p) / imag.q
                    at.append(mpmath.mpc(real, imag) if imag else real)
                values.append([mpmath.mpmathify(v) for v in work(*at)])
        with mpmath.workdps(60):
            size = max([abs(v) for v in values[1]] + [mpmath.mpf(1)])
            if not mpmath.isfinite(size) or any(abs(a - b) > mpmath.mpf(10) ** -35 * size for a, b in zip(*values)):
                return None
            # Terms that cancel leave a little that is no digit of the result.
            clean = [mpmath.mpf(0) if abs(v) < mpmath.mpf(10) ** -35 * size else _clean_mp(v) for v in values[1]]
        cells = iter(clean)
        return [[next(cells) for _ in row] for row in rows]
    except Exception:
        return None


def _exact_value(expr: Any, point: Dict[sp.Symbol, Any]) -> Any:
    """The value of `expr` at a point to 30 digits, or None where that many cannot be had."""
    if isinstance(expr, (list, tuple)):
        return [_exact_value(e, point) for e in expr]
    if isinstance(expr, sp.MatrixBase):
        return [[_exact_value(expr[r, c], point) for c in range(expr.cols)] for r in range(expr.rows)]
    try:
        exact = {k: sp.Rational(v) if isinstance(v, sp.Float) else v for k, v in point.items()}
        value = expr.subs(exact).evalf(30, maxn=3000, strict=True)
        if not value.is_number or value.has(sp.nan, sp.zoo, sp.oo, -sp.oo):
            return None
        real, imag = value.as_real_imag()
        with mpmath.workdps(30):
            return mpmath.mpc(str(real), str(imag)) if imag != 0 else mpmath.mpf(str(real))
    except Exception:
        return None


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


def _zero_under(expr: Any, parts: Sequence[Any] = (), timeout_s: float = 3.0) -> bool:
    """Whether an expression in complex numbers and their conjugates is shown to be 0, given the equations among `parts`."""
    def bare(e: Any) -> Any:
        # |z| and z are tied by |z|^2 == z Conjugate[z], which SymPy does not use where z may be complex.
        e = sp.sympify(e).replace(lambda n: isinstance(n, sp.Pow) and isinstance(n.base, sp.Abs) and n.exp.is_integer and n.exp.is_even,
                                  lambda n: (n.base.args[0] * sp.conjugate(n.base.args[0])) ** (n.exp / 2))
        return sp.expand(sp.together(e).as_numer_denom()[0])

    def work() -> bool:
        if sp.simplify(expr) == 0:
            return True
        plain = bare(expr)
        if plain == 0:
            return True
        given = [bare(p.lhs - p.rhs) for p in parts if isinstance(p, sp.Equality)]
        given = [g for g in given if g != 0]
        given += [g for g in (sp.expand(sp.conjugate(g)) for g in given) if g not in given]
        if not given:
            return False
        # A number and its conjugate are taken as two unknowns, so what follows for these holds for the numbers.
        kinds = (sp.Symbol, sp.conjugate, sp.Abs)
        inside = [a for e in [plain] + given for a in sp.preorder_traversal(e) if isinstance(a, kinds)]
        names = {a: sp.Dummy(f"g{i}") for i, a in enumerate(sorted(set(inside), key=lambda a: (-sp.count_ops(a), sp.default_sort_key(a))))}
        flat = [e.xreplace(names) for e in [plain] + given]
        gens = sorted({s for e in flat for s in e.free_symbols}, key=lambda s: s.name)
        if not all(e.is_polynomial(*gens) for e in flat):
            return False
        return sp.groebner(flat[1:], *gens, order="grevlex").contains(flat[0])

    try:
        return bool(_with_timeout(timeout_s, work, default=False))
    except Exception:
        return False


def _far_from_zero(expr: Any, point: Dict[sp.Symbol, Any]) -> bool:
    """Whether a value is clearly not 0 beside the terms that it is the sum of. The point is known to about twelve digits."""
    value = _eval_numeric(expr, point)
    if value is None or isinstance(value, list):
        return False
    sizes = [_eval_numeric(t, point) for t in sp.Add.make_args(sp.expand(expr))]
    return bool(abs(value) > mpmath.mpf("1e-7") * (1e-3 + max([abs(t) for t in sizes if t is not None and not isinstance(t, list)] or [1])))


def _atoms_of(expr: Any, *kinds: Any) -> Set[Any]:
    if isinstance(expr, (list, tuple)):
        return {a for e in expr for a in _atoms_of(e, *kinds)}
    return set(expr.atoms(*kinds)) if hasattr(expr, "atoms") else set()


def _deltas_agree(diff: Any, assump_map: Dict[str, Dict[str, Any]]) -> bool:
    """Whether terms with delta functions of one real variable cancel once each delta is taken at its own point."""
    if not hasattr(diff, "expand"):
        return False
    if sp.expand(diff) == 0:
        return True
    symbols = {s for d in diff.atoms(sp.DiracDelta) for s in d.args[0].free_symbols}
    for x in symbols:
        others = symbols - {x}
        if all(assump_map.get(s.name, {}).get("real") or assump_map.get(s.name, {}).get("positive") for s in others):
            try:
                if sp.expand(diff.expand(diracdelta=True, wrt=x)) == 0:
                    return True
            except Exception:
                continue
    return False


def _surely_nonzero(expr: Any, point: Dict[sp.Symbol, Any]) -> bool:
    """Whether a difference is not zero at a point, however small it is beside what it is the difference of. Two sides that agree
    to nine digits may still differ, and only a value known to 30 digits, twice over, says so."""
    try:
        if expr.atoms(sp.Float, sp.Integral, sp.Sum, sp.Product):
            return False
        at = expr.subs({k: _as_fractions(v) for k, v in point.items()})
        one, two = (at.evalf(n, maxn=400, strict=True) for n in (30, 45))
        return bool(two.is_number and two.is_finite and two != 0 and abs(one - two) <= abs(two) * sp.Float("1e-20"))
    except Exception:
        return False


_INEQUALITIES = (sp.StrictGreaterThan, sp.GreaterThan, sp.StrictLessThan, sp.LessThan)


def _claim_truth(pred: Any, point: Dict[sp.Symbol, Any], exactly: bool = False) -> Optional[bool]:
    """Whether a claim holds at a point, or None where that is too close to call. At a point of whole numbers and fractions it can be
    asked "exactly": SymPy then settles it without rounding, a tie included."""
    if pred is sp.true or pred is True:
        return True
    if pred is sp.false or pred is False:
        return False
    if isinstance(pred, (sp.And, sp.Or)):
        parts = [_claim_truth(a, point, exactly) for a in pred.args]
        settles = isinstance(pred, sp.Or)
        if any(v is settles for v in parts):
            return settles
        return None if any(v is None for v in parts) else not settles
    if isinstance(pred, sp.Not):
        inner = _claim_truth(pred.args[0], point, exactly)
        return None if inner is None else not inner
    if not isinstance(pred, _INEQUALITIES + (sp.Equality, sp.Unequality)):
        return _eval_pred(pred, point)
    rough = bool(pred.atoms(sp.Integral, sp.Sum, sp.Product))
    if exactly:
        if rough:
            return None
        try:
            left, right = pred.lhs.subs(point), pred.rhs.subs(point)
            if any(not e.is_number or e.has(sp.nan, sp.zoo, sp.oo, -sp.oo) for e in (left, right)):
                return None
            told = pred.func(left, right)
        except Exception:
            return None
        return True if told is sp.true else False if told is sp.false else None
    value = _eval_numeric if rough else _exact_value
    left, right = value(pred.lhs, point), value(pred.rhs, point)
    if left is None or right is None:
        return None
    with mpmath.workdps(40):
        near = abs(left - right) <= mpmath.mpf("1e-9" if rough else "1e-20") * max(abs(left), abs(right))
        if isinstance(pred, sp.Equality):
            return True if near else False
        if near:
            return None
        if isinstance(pred, sp.Unequality):
            return True
        if isinstance(left, mpmath.mpc) or isinstance(right, mpmath.mpc):
            return None
        return bool(left > right) == isinstance(pred, (sp.StrictGreaterThan, sp.GreaterThan))


def _within_domain(props: Dict[str, Any], value: Any) -> bool:
    return not (
        (props.get("positive") and value <= 0) or (props.get("nonnegative") and value < 0)
        or (props.get("negative") and value >= 0) or (props.get("nonpositive") and value > 0)
        or (props.get("nonzero") and value == 0) or (props.get("integer") and value != int(value)))


def _plain_points(claim: Any, vars_list: Sequence[sp.Symbol], assump_map: Dict[str, Dict[str, Any]], rng: random.Random, held: Set[sp.Symbol]):
    """0, 1 and -1 and the numbers written in the claim, where one that holds nearly everywhere tends to fail."""
    written = sorted((r for r in claim.atoms(sp.Rational) if abs(r) not in (0, 1)), key=lambda r: (abs(r), r))[:4]
    values = [sp.Integer(0), sp.Integer(1), sp.Integer(-1)] + [v for r in written for v in (r, -r)]
    together = [dict.fromkeys(vars_list, v) for v in values]
    apart = [{**{k: sp.Rational(round(float(x), 2)).limit_denominator(100) for k, x in _draw_point(vars_list, assump_map, rng).items()}, one: v}
             for one in vars_list for v in values] if len(vars_list) > 1 else []
    for point in together + apart:
        if all(_within_domain(assump_map.get(k.name, {}), v) and not (k in held and v < 0) for k, v in point.items()):
            yield point


def _search_for_failure(claim: Any, starts: Sequence[Dict[sp.Symbol, Any]], vars_list: Sequence[sp.Symbol], assump_map: Dict[str, Dict[str, Any]],
                        assum_parts: Sequence[Any], held: Set[sp.Symbol], until: float) -> Optional[Dict[sp.Symbol, Any]]:
    """Goes downhill from points where an inequality holds to where it is closest to failing. Random points miss a narrow gap."""
    wanted = [r for r in (claim.args if isinstance(claim, sp.And) else (claim,)) if isinstance(r, _INEQUALITIES)]
    if not wanted or claim.atoms(sp.Integral, sp.Sum, sp.Product):
        return None
    try:
        margins = sp.lambdify(list(vars_list), [r.gts - r.lts for r in wanted], modules=["mpmath"])
        limits = sp.lambdify(list(vars_list), [r.gts - r.lts for r in assum_parts if isinstance(r, _INEQUALITIES)], modules=["mpmath"])
    except Exception:
        return None
    domains = [assump_map.get(v.name, {}) for v in vars_list]

    def margin(at: List[float]) -> float:
        if any(abs(x) > 1e6 or not _within_domain(d, x) or (v in held and x < 0) for v, d, x in zip(vars_list, domains, at)):
            return math.inf
        try:
            if any(mpmath.im(x) != 0 or x < 0 for x in limits(*at)):
                return math.inf
            values = margins(*at)
            return math.inf if any(mpmath.im(x) != 0 or mpmath.isnan(x) for x in values) else float(min(mpmath.re(x) for x in values))
        except Exception:
            return math.inf

    for start in starts:
        at = [float(start[v]) for v in vars_list]
        best = margin(at)
        steps = [max(1.0, abs(x) / 2) for x in at]
        for _ in range(60):
            if time.monotonic() > until:
                return None
            moved = False
            for i, whole in enumerate(d.get("integer") for d in domains):
                for way in (1, -1):
                    step = max(1, round(steps[i])) if whole else steps[i]
                    there = at[:i] + [at[i] + way * step] + at[i + 1:]
                    value = margin(there)
                    if value < best:
                        at, best, moved = there, value, True
                        break
            if best < 0:
                point = {v: sp.Integer(int(x)) if d.get("integer") else sp.Rational(x) for v, d, x in zip(vars_list, domains, at)}
                if all(_eval_pred(p, point) is not False for p in assum_parts) and _claim_truth(claim, point) is False:
                    return point
            if not moved:
                steps = [x / 2 for x in steps]
                if max(steps) < 1e-7:
                    break
    return None


_CASE_HEADS = (sp.Abs, sp.sign, sp.Max, sp.Min)
_TAME_HEADS = _CASE_HEADS + (sp.exp, sp.log, sp.sin, sp.cos, sp.tan, sp.sinh, sp.cosh, sp.tanh, sp.asin, sp.acos, sp.atan)


def _has_cases(c: Any) -> bool:
    """Whether a condition may hold in several separate parts, as |x| == |y|, x^2 == 4 or p || q. A linear one leaves one piece, and so
    does one that only leaves something out."""
    if isinstance(c, sp.And):
        return any(_has_cases(a) for a in c.args)
    if not isinstance(c, sp.core.relational.Relational):
        return isinstance(c, sp.logic.boolalg.BooleanFunction)
    if isinstance(c, sp.Unequality):
        return False
    gap = c.lhs - c.rhs
    if gap.atoms(*_CASE_HEADS):
        return True
    if any(not isinstance(f, _TAME_HEADS) for f in gap.atoms(sp.Function)):
        return False
    try:
        return sp.Poly(gap, *sorted(gap.free_symbols, key=str)).total_degree() > 1
    except Exception:
        return True


class _TooMany(Exception):
    """Conditions with too many cases to go through."""


class _Parts:
    """Values from every part of what the conditions allow. A condition with several cases holds in parts that random values with their
    signs turned may never reach, and agreement in one part says nothing of the others. The conditions are taken apart at "or", at
    absolute values, at factors and at roots, and values are drawn in each part, with either sign of the quantities in "own" wherever
    the part has it. As quodParts in check.wl.

    points: real values. far: large ones. turned: complex values, for quantities in "loose". all: whether each part was reached or
    shown to be empty."""

    def __init__(self, conditions: Sequence[Any], own: Sequence[Any], loose: Sequence[Any], assump_map: Dict[str, Dict[str, Any]],
                 rng: random.Random, until: float, few: bool = False) -> None:
        self.rng, self.until, self.few, self.assump_map = rng, until, few, assump_map
        self.points: List[Dict[Any, Any]] = []
        self.far: List[Dict[Any, Any]] = []
        self.turned: List[Dict[Any, Any]] = []
        self.all = True
        self.big = False
        numbers = {abs(r) for c in conditions for r in c.atoms(sp.Rational) if r != 0 and abs(r) < 10**6}
        self.written = sorted(float(r) for r in numbers)[:8]
        self.conditions = list(conditions)
        whole = _free_vars(list(conditions) + list(own))
        self.own, self.loose = [v for v in whole if v in set(own)], set(loose)
        groups: List[Tuple[List[Any], List[Any]]] = []
        left = list(whole)
        while left:
            known = {left[0]}
            while True:
                grown = known.union(*[c.free_symbols & set(whole) for c in conditions if c.free_symbols & known])
                if grown == known:
                    break
                known = grown
            groups.append(([v for v in whole if v in known], [c for c in conditions if c.free_symbols & known]))
            left = [v for v in left if v not in known]
        drawn: List[Tuple[List[Any], List[Any], List[Any]]] = []
        for names, given in groups:
            if not given:
                drawn.append(([_draw_point(names, assump_map, rng, flipped=frozenset(v for v in names if self.either(v) and rng.random() < 0.5))
                               for _ in range(8)], [], []))
                continue
            cased = any(_has_cases(c) for c in given)
            got = self.reach(names, given, [v for v in names if v in self.own] if cased else [])
            if got is None or not got[0]:
                self.all = False
                return
            drawn.append(got)
        most = max(len(g[0]) for g in drawn)
        # Each point of each group at least once, and with others of the other groups.
        count = max(most, min(40, most * (2 if sum(len(g[0]) > 1 for g in drawn) > 1 else 1)))
        columns = []
        for points, _, _ in drawn:
            points = rng.sample(points, len(points))
            columns.append([points[k % len(points)] for k in range(count)])
        self.points = [{k: v for part in row for k, v in part.items()} for row in zip(*columns)]
        for place, (_, far, _) in enumerate(drawn):
            for point in far[:24]:
                self.far.append({k: v for i, g in enumerate(drawn) for k, v in (point if i == place else rng.choice(g[0])).items()})
        if any(g[2] for g in drawn):
            self.turned = [{k: v for g in drawn for k, v in rng.choice(g[2] or g[0]).items()} for _ in range(min(12, 2 * max(len(g[2]) for g in drawn)))]

    def props(self, v: Any) -> Dict[str, Any]:
        return self.assump_map.get(v.name, {})

    def either(self, v: Any) -> bool:
        return not any(self.props(v).get(k) for k in ("positive", "negative", "nonnegative", "nonpositive"))

    def met(self, c: Any, point: Dict[Any, Any]) -> bool:
        if isinstance(c, sp.Equality):
            a, b = _eval_numeric(c.lhs, point, dps=50), _eval_numeric(c.rhs, point, dps=50)
            if a is not None and b is not None and not isinstance(a, list) and not isinstance(b, list):
                return bool(abs(a - b) <= mpmath.mpf("1e-20") * (1 + max(abs(a), abs(b))))
        return _claim_truth(c, point) is True or _eval_pred(c, point) is True if not isinstance(c, (sp.Equality, *_INEQUALITIES)) \
            else _claim_truth(c, point) is True or _claim_truth(c, point, True) is True

    # Taking the conditions apart. A case is a list of (expression, sort): the expression is zero, "=", or positive, ">", or not negative, ">=".

    def cases(self, c: Any) -> List[List[Tuple[Any, str]]]:
        if c is sp.true:
            return [[]]
        if c is sp.false:
            return []
        if isinstance(c, sp.And):
            return self.both([self.cases(a) for a in c.args])
        if isinstance(c, sp.Or):
            return [case for a in c.args for case in self.cases(a)]
        if isinstance(c, sp.Not) and isinstance(c.args[0], sp.core.relational.Relational):
            return self.cases(c.args[0].negated)
        if isinstance(c, sp.logic.boolalg.BooleanFunction):
            plain = sp.to_nnf(c, simplify=False)
            if isinstance(plain, (sp.And, sp.Or)):
                return self.cases(plain)
            raise _TooMany
        if isinstance(c, sp.Equality):
            return self.smooth(c.lhs - c.rhs, "=")
        if isinstance(c, _INEQUALITIES):
            return self.smooth(c.gts - c.lts, ">" if isinstance(c, (sp.StrictGreaterThan, sp.StrictLessThan)) else ">=")
        # What else is said, as Element[x, Integers] or x != 0, is only looked at in the values.
        return [[]]

    def both(self, lists: Sequence[List[List[Tuple[Any, str]]]]) -> List[List[Tuple[Any, str]]]:
        out: List[List[Tuple[Any, str]]] = [[]]
        for one in lists:
            out = [a + b for a in out for b in one if not self.clash(a + b)]
            if len(out) > 300 or time.monotonic() > self.until:
                raise _TooMany
        return out

    @staticmethod
    def clash(case: Sequence[Tuple[Any, str]]) -> bool:
        return any(e.is_number and not (e == 0 if s == "=" else e > 0 if s == ">" else e >= 0) for e, s in case if e.is_number and e.is_real)

    def smooth(self, gap: Any, sort: str) -> List[List[Tuple[Any, str]]]:
        """The cases of an expression with absolute values, signs and the like."""
        nodes = [n for n in gap.atoms(*_CASE_HEADS) if not any(a.atoms(*_CASE_HEADS) for a in n.args)]
        if not nodes:
            return self.factors(gap, sort)
        node = min(nodes, key=str)
        if isinstance(node, (sp.Abs, sp.sign)):
            of = node.args[0]
            if of.is_real is not True and any(s.is_real is not True for s in of.free_symbols):
                raise _TooMany
            picks = [([(of, ">")], of if isinstance(node, sp.Abs) else sp.Integer(1)), ([(-of, ">")], -of if isinstance(node, sp.Abs) else sp.Integer(-1)),
                     ([(of, "=")], sp.Integer(0))]
        else:
            way = 1 if isinstance(node, sp.Max) else -1
            picks = [([(way * (a - b), ">=") for b in node.args if b != a], a) for a in node.args]
        out = []
        for extra, value in picks:
            for more in self.smooth(gap.xreplace({node: value}), sort):
                if not self.clash(extra + more):
                    out.append(extra + more)
        if len(out) > 300:
            raise _TooMany
        return out

    def factors(self, gap: Any, sort: str) -> List[List[Tuple[Any, str]]]:
        gap = sp.nsimplify(gap, rational=True) if gap.atoms(sp.Float) else gap
        if gap.is_number:
            return [] if self.clash([(gap, sort)]) else [[]]
        over, under = sp.fraction(sp.factor(sp.together(gap)))
        if sort == "=":
            bases = [f.base if isinstance(f, sp.Pow) and f.exp.is_positive else f for f in sp.Mul.make_args(over)]
            for k, b in enumerate(bases):
                if isinstance(b, sp.Add) and len(b.args) == 2:
                    # e^x == e^y holds only where x == y.
                    ratio = sp.powsimp(-b.args[0] / b.args[1])
                    bases[k] = ratio.exp if isinstance(ratio, sp.exp) and ratio.exp.is_real else b
            return [[(b, "=")] for b in dict.fromkeys(bases) if not b.is_number and b.is_zero is not False and not self.rootless(b)]
        # Each way for the factors to have the sign that is asked for together.
        sign, odd, even = 1, [], []
        for f in sp.Mul.make_args(over) + sp.Mul.make_args(under):
            if f.is_positive or f.is_negative:
                sign *= 1 if f.is_positive else -1
            elif isinstance(f, sp.Pow) and f.exp.is_Integer:
                (even if f.exp % 2 == 0 else odd).append(f.base)
            elif f.is_nonnegative or f.is_nonpositive:
                sign *= 1 if f.is_nonnegative else -1
                even.append(f)
            else:
                odd.append(f)
        nought = [[(b, "=")] for b in dict.fromkeys(even)] if sort == ">=" else []
        if not odd:
            return [[]] if sign > 0 else nought
        if len(odd) > 4:
            return [[(gap, sort)]] + nought
        out = []
        for signs in itertools.product((1, -1), repeat=len(odd)):
            if math.prod(signs) == sign:
                out.append([(f if s > 0 else -f, sort) for f, s in zip(odd, signs)])
        return out + nought

    @staticmethod
    def rootless(e: Any) -> bool:
        """Whether a polynomial of one quantity has no real root."""
        try:
            return len(e.free_symbols) == 1 and e.is_polynomial() and sp.Poly(e).count_roots() == 0
        except Exception:
            return False

    # Values in a part.

    def solved(self, zeros: Sequence[Any], order: Sequence[Any]) -> List[Dict[Any, Any]]:
        """What the equations of a case give for some quantities in terms of the others, for each root."""
        zeros = [z for z in zeros if z != 0]
        if not zeros:
            return [{}]
        if any(z.is_number for z in zeros):
            return []
        gap = min(zeros, key=lambda z: len(z.free_symbols))
        best = None
        for v in reversed([v for v in order if v in gap.free_symbols]):
            try:
                poly = sp.Poly(gap, v)
                rank = (poly.degree(), not poly.LC().is_number)
                if poly.degree() > 2 and gap.free_symbols != {v}:
                    rank = (9, True)
            except Exception:
                rank = (9, True)
            if best is None or rank < best[0]:
                best = (rank, v)
        rank, v = best
        if rank[0] == 9 and not self.once(gap, v):
            # Solving such an equation may leave some of its solutions out.
            self.all = False
        others = [w for w in order if w != v]
        if rank[0] == 2:
            poly = sp.Poly(gap, v)
            under = sp.factor(poly.discriminant())
            if under.is_nonpositive and not under.is_negative:
                # As x^2 + y^2 == 0: only where the root is a double one.
                double = -poly.coeff_monomial(v) / (2 * poly.LC())
                out = []
                for rest in self.solved([sp.numer(sp.together(z.xreplace({v: double}))).expand() for z in zeros if z is not gap] + [-under], others):
                    out.append({**rest, v: sp.simplify(double.xreplace(rest))})
                return out
        try:
            roots = _with_timeout(max(0.1, min(2.0, self.until - time.monotonic())), lambda: sp.real_roots(sp.Poly(gap, v), multiple=False) if 2 < rank[0] < 9 else sp.solve(gap, v))
            roots = [root.evalf(45) if root.atoms(sp.CRootOf) else root for root in (r[0] if isinstance(r, tuple) else r for r in roots)]
        except Exception:
            roots = None
        if roots is None:
            self.all = False
            return []
        out = []
        for root in roots:
            if root.has(sp.I) or v in root.free_symbols or root.is_real is False:
                continue
            for rest in self.solved([sp.together(z.xreplace({v: root})).as_numer_denom()[0].expand() for z in zeros if z is not gap], others):
                out.append({**rest, v: root.xreplace(rest)})
        return out

    @staticmethod
    def once(gap: Any, v: Any) -> bool:
        """Whether an equation has one real solution at most, as e^(2 x) == a or x^(1/2) == a."""
        nodes = [n for n in gap.atoms(sp.exp, sp.log, sp.sinh, sp.tanh, sp.atan, sp.Pow) if v in n.free_symbols]
        outer = [n for n in nodes if not any(n in o.atoms(type(n)) for o in nodes if o != n)]
        if len(outer) != 1:
            return False
        node, mark = outer[0], sp.Dummy("mark")
        inner, rest = node.args[0], gap.xreplace({node: mark})
        if isinstance(node, sp.Pow) and not (node.exp.is_Rational and (node.exp.q > 1 or node.exp.p % 2)):
            return False
        return v not in rest.free_symbols and rest.is_polynomial(mark) and sp.degree(rest, mark) == 1 and inner.is_polynomial(v) and sp.degree(inner, v) == 1

    def size(self) -> float:
        if self.big:
            return self.rng.choice([37.0, 413.0] + [1.5 * w + 0.1 for w in self.written if 4 < w < 1e5])
        low, high = self.rng.choices([(0.35, 4.65), (0.02, 0.98), (4.0, 20.0)], weights=[2, 1, 1])[0]
        return self.rng.uniform(low, high)

    def pick(self, free: Sequence[Any], bounds: Sequence[Tuple[Any, Any, List[Any], bool]]) -> Optional[Dict[Any, Any]]:
        """Values for the free quantities one after the other, each within what the bounds leave it."""
        at: Dict[Any, Any] = {}
        order = self.rng.sample(list(free), len(free))
        waiting = list(bounds)
        for n, v in enumerate(order):
            ranges = [(-math.inf, math.inf)]
            known = set(order[:n + 1])
            for bound in [b for b in waiting if v in b[0].free_symbols and b[0].free_symbols <= known]:
                waiting.remove(bound)
                f, call, names, _ = bound
                def value(x: Any) -> Any:
                    y = call(*[x if s == v else float(at[s]) for s in names])
                    return y if isinstance(y, (int, float)) and math.isfinite(y) else None
                degree = sp.degree(f, v) if f.is_polynomial(v) else 9
                if degree > 2:
                    continue
                c, p, m = value(0.0), value(1.0), value(-1.0)
                if None in (c, p, m):
                    return None
                a, b = ((p + m) / 2 - c if degree == 2 else 0.0), (p - m) / 2
                if abs(a) < 1e-12:
                    allowed = [(-c / b, math.inf)] if b > 1e-12 else [(-math.inf, -c / b)] if b < -1e-12 else [(-math.inf, math.inf)] if c >= -1e-12 else []
                else:
                    under = b * b - 4 * a * c
                    if under <= 0:
                        allowed = [(-math.inf, math.inf)] if a > 0 else []
                    else:
                        one, two = sorted(((-b - math.sqrt(under)) / (2 * a), (-b + math.sqrt(under)) / (2 * a)))
                        allowed = [(-math.inf, one), (two, math.inf)] if a > 0 else [(one, two)]
                ranges = [(max(p1, q1), min(p2, q2)) for p1, p2 in ranges for q1, q2 in allowed if max(p1, q1) <= min(p2, q2)]
            if not ranges:
                return None
            low, high = self.rng.choice(ranges)
            if self.props(v).get("integer"):
                least = math.ceil(low - 1e-9) if low > -math.inf else (math.floor(high) - 6 if high < math.inf else -7)
                most = math.floor(high + 1e-9) if high < math.inf else least + (6 if low > -math.inf else 14)
                if least > most:
                    return None
                at[v] = sp.Integer(self.rng.randint(least, most))
                continue
            if low == -math.inf and high == math.inf:
                x, room = self.size() * self.rng.choice((1, -1)), 1.0
            elif high == math.inf:
                room = self.size()
                x = low + room
            elif low == -math.inf:
                room = self.size()
                x = high - room
            else:
                room = high - low
                x = low + room * self.rng.uniform(0.04, 0.96)
            at[v] = sp.Rational(x).limit_denominator(max(20, min(10**9, int(20 / max(room, 1e-8)))))
        return at

    def empty(self, case: Sequence[Tuple[Any, str]]) -> bool:
        """Whether a case is shown to hold nowhere: not even with each product and each function in it taken for a quantity of its own."""
        rows: List[Tuple[Dict[Any, Any], Any, str]] = []
        seen: Set[Any] = set()

        def linear(e: Any) -> Tuple[Dict[Any, Any], Any]:
            row: Dict[Any, Any] = {}
            alone = sp.Integer(0)
            for term, factor in sp.expand(e).as_coefficients_dict().items():
                if term.is_number:
                    alone += factor * term
                    continue
                row[term] = row.get(term, 0) + factor
                if term not in seen:
                    seen.add(term)
                    for sort, way, said in ((">", 1, term.is_positive), (">", -1, term.is_negative), (">=", 1, term.is_nonnegative), (">=", -1, term.is_nonpositive)):
                        if said:
                            rows.append(({term: sp.Integer(way)}, sp.Integer(0), sort))
                            break
            return row, alone

        for e, sort in case:
            row, alone = linear(e)
            rows.append((row, alone, sort))
            if sort == "=":
                rows.append(({t: -f for t, f in row.items()}, -alone, ">="))
        if any(not f.is_rational for row, alone, _ in rows for f in [alone, *row.values()]):
            return False
        # Fourier and Motzkin: one quantity after the other is taken out, until only numbers are left.
        while True:
            if any(not row and not (alone > 0 if sort == ">" else alone >= 0) for row, alone, sort in rows):
                return True
            rows = [r for r in rows if r[0]]
            if not rows or len(rows) > 400 or time.monotonic() > self.until:
                return False
            term = min({t for row, _, _ in rows for t in row},
                       key=lambda t: (sum(bool(r[0].get(t, 0) > 0) for r in rows) * sum(bool(r[0].get(t, 0) < 0) for r in rows), str(t)))
            above, below = [r for r in rows if r[0].get(term, 0) > 0], [r for r in rows if r[0].get(term, 0) < 0]
            rows = [r for r in rows if term not in r[0]]
            for one, first, sort1 in above:
                for two, second, sort2 in below:
                    f, g = -two[term], one[term]
                    row = {t: f * one.get(t, 0) + g * two.get(t, 0) for t in {**one, **two} if t != term}
                    rows.append(({t: x for t, x in row.items() if x != 0}, f * first + g * second, ">" if ">" in (sort1, sort2) else ">="))

    def reach(self, names: Sequence[Any], given: Sequence[Any], mine: Sequence[Any]) -> Optional[Tuple[List[Any], List[Any], List[Any]]]:
        """Points in every part of one group of conditions, with either sign of the quantities in "mine"."""
        def real(v: Any) -> Any:
            props = {k: True for k in ("positive", "negative", "nonnegative", "nonpositive", "integer", "nonzero") if self.props(v).get(k)}
            return sp.Dummy(v.name, **(props or {}), **({} if props.get("integer") or any(k in props for k in ("positive", "negative", "nonnegative", "nonpositive")) else {"real": True}))
        stand = {v: real(v) for v in names}
        back = {d: v for v, d in stand.items()}
        order = [stand[v] for v in mine] + [stand[v] for v in names if v not in mine]
        try:
            cases = self.both([self.cases(c.xreplace(stand) if hasattr(c, "xreplace") else c) for c in given])
        except _TooMany:
            return None
        points: List[Any] = []
        far: List[Any] = []
        turned: List[Any] = []
        declared = [(d, ">") if d.is_positive else (-d, ">") if d.is_negative else (d, ">=") if d.is_nonnegative else (-d, ">=") if d.is_nonpositive else None for d in order]
        for case in cases:
            case = [(e, s) for e, s in dict.fromkeys(case) if not e.is_number] + [d for d in declared if d is not None]
            if time.monotonic() > self.until:
                return None
            found_any = False
            roots = self.solved([e for e, s in case if s == "="], order)
            for root in roots:
                free = [d for d in order if d not in root]
                rest = [(sp.together(e.xreplace(root)), s) for e, s in case if s != "="]
                # A root is real where what stands under it isn't negative.
                rest += [(p.base, ">=") for x in root.values() for p in x.atoms(sp.Pow) if p.exp.is_Rational and p.exp.q % 2 == 0 and not p.base.is_nonnegative]
                if self.clash(rest):
                    continue
                turnable = [d for d in order if d in {stand[v] for v in mine} and not d.is_nonnegative and not d.is_nonpositive
                            and not (d in root and root[d].is_number)]
                if len(turnable) <= 4:
                    wants = [dict(zip(turnable, s)) for s in itertools.product((1, -1), repeat=len(turnable))]
                else:
                    wants = [dict.fromkeys(turnable, 1), dict.fromkeys(turnable, -1)] + [{**dict.fromkeys(turnable, 1), d: -1} for d in turnable] + [
                        {d: self.rng.choice((1, -1)) for d in turnable} for _ in range(8)]
                for want in wants:
                    got, large = self.draw(root, free, rest + [(sp.together(root.get(d, d)) * s, ">") for d, s in want.items()], given, back, order)
                    if got:
                        found_any = True
                        points += got
                        far += large
                    elif not free and not root:
                        continue
                if turned is not None and any(back[d] in self.loose for d in order):
                    turned += self.turn(root, free, given, back, order, points[-2:] if found_any else [])
            # A part of which nothing was found is empty only where that is shown.
            if not found_any and not self.empty(case):
                got = []
                for root in roots:
                    free = [d for d in order if d not in root]
                    got += self.draw(root, free, [(sp.together(e.xreplace(root)), s) for e, s in case if s != "="], given, back, order)[0]
                if got:
                    points += got
                else:
                    self.all = False
        unique = list({tuple(sorted(((k.name, v) for k, v in p.items()), key=lambda x: x[0])): p for p in points}.values())
        return unique, far, turned

    def draw(self, root: Dict[Any, Any], free: Sequence[Any], case: Sequence[Tuple[Any, str]], given: Sequence[Any], back: Dict[Any, Any],
             order: Sequence[Any]) -> Tuple[List[Any], List[Any]]:
        if self.clash(case):
            return [], []
        case = [(e, s) for e, s in case if not e.is_number]
        # Over a denominator the sign is that of the product.
        bounds = []
        for e, sort in case:
            over, under = sp.fraction(e)
            e = over if under.is_positive else -over if under.is_negative else sp.expand(over * under)
            names = sorted(e.free_symbols, key=lambda s: s.name)
            if not set(names) <= set(free):
                return [], []
            bounds.append((e, sp.lambdify(names, e, modules="math"), names, sort == ">"))
        got: List[Any] = []
        large: List[Any] = []

        def one() -> Optional[Dict[Any, Any]]:
            try:
                at = self.pick(free, bounds)
                if at is None or any(value < -1e-12 or strict and value <= 0 for value, strict in ((call(*[float(at[s]) for s in names]), strict) for _, call, names, strict in bounds)):
                    return None
            except (ValueError, OverflowError, ZeroDivisionError, TypeError):
                return None
            point = {back[d]: at[d] if d in at else root[d].xreplace(at) for d in order}
            if any(x.has(sp.zoo, sp.nan, sp.oo) for x in point.values()):
                return None
            for v, x in point.items():
                props = self.props(v)
                if props.get("integer") and x.is_integer is not True or any(props.get(k) for k in ("nonzero", "positive", "negative")) and x.is_zero is not False:
                    return None
            return point if all(self.met(c, point) for c in given) else None

        # Where a condition was not used to draw by, as a remainder, more tries are needed.
        odd = any(not isinstance(c, (sp.Equality, sp.Unequality, sp.And, sp.Or, *_INEQUALITIES)) or
                  any(not isinstance(f, _TAME_HEADS) for f in c.atoms(sp.Function)) for c in given)
        for tries in range(1 if not free else 80 if odd else 40):
            if len(got) >= (1 if self.few else 2) or time.monotonic() > self.until:
                break
            point = one()
            if point is not None and point not in got:
                got.append(point)
        if got and free and not self.few:
            self.big = True
            point = one()
            self.big = False
            if point is not None:
                large.append(point)
        return got, large

    def turn(self, root: Dict[Any, Any], free: Sequence[Any], given: Sequence[Any], back: Dict[Any, Any], order: Sequence[Any], found: Sequence[Any]) -> List[Any]:
        """Complex values: a real point turned by phases, or the equations of a part at complex values of the rest."""
        def phase() -> Any:
            angle = self.rng.uniform(-3, 3)
            return sp.Rational(round(math.cos(angle) * 100), 100) + sp.I * sp.Rational(round(math.sin(angle) * 100), 100)

        def unit() -> Any:
            m, n = self.rng.randint(1, 9), self.rng.randint(1, 9)
            return (sp.Integer(m * m - n * n) + 2 * m * n * sp.I * self.rng.choice((1, -1))) / (m * m + n * n)

        got = []
        for point in found:
            same = unit()
            got.append({v: sp.expand(x * same) if v in self.loose else x for v, x in point.items()})
            got.append({v: sp.expand(x * unit()) if v in self.loose else x for v, x in point.items()})
        if found:
            for _ in range(2):
                at = {d: sp.expand(sp.Rational(round(self.size() * 100), 100) * phase()) if back[d] in self.loose else self.rng.choice(found)[back[d]] for d in free}
                got.append({back[d]: at[d] if d in at else sp.expand(root[d].xreplace(at)) for d in order})
        return [p for p in got if any(x.has(sp.I) for x in p.values()) and not any(x.has(sp.zoo, sp.nan) for x in p.values()) and all(self.met(c, p) for c in given)]


def _parts_of(conditions: Sequence[Any], own: Sequence[Any], loose: Sequence[Any], assump_map: Dict[str, Dict[str, Any]], rng: random.Random,
              deadline: float, few: bool = False, sides: Sequence[Any] = ()) -> Optional[_Parts]:
    """The parts of what the conditions allow the quantities in "own", or None where no condition on them has cases, so that random
    values will do. A sum, an integral or a function's value counts as one more quantity, that of the step where "sides" name it."""
    beside = _atoms_of(list(sides), sp.core.function.AppliedUndef, sp.Derivative, sp.Integral, sp.Sum, sp.Product, sp.Limit)
    flat = [p for c in conditions for p in _flatten_and(c) if isinstance(p, sp.Basic)]
    calls = sorted({n for c in flat for n in c.atoms(sp.core.function.AppliedUndef, sp.Derivative, sp.Integral, sp.Sum, sp.Product, sp.Limit)
                    if not (isinstance(n, sp.core.function.AppliedUndef) and n.func.__name__ == "Element")}, key=lambda n: -sp.count_ops(n))
    stands = {n: sp.Dummy(f"value {k}", **_stated_of(n, flat)) for k, n in enumerate(calls)}
    known = {**assump_map, **{d.name: _stated_of(n, flat) for n, d in stands.items()}}
    flat = [c for c in (c.xreplace(stands) for c in flat) if c is not sp.true]
    linked = set(own) | {d for n, d in stands.items() if n in beside}
    while True:
        grown = linked.union(*[c.free_symbols for c in flat if c.free_symbols & linked])
        if grown == linked:
            break
        linked = grown
    if not any(_has_cases(c) and c.free_symbols & linked for c in flat):
        return None
    limit = min(6.0, max(0.5, deadline - time.monotonic()))
    parts: List[_Parts] = []

    def work() -> bool:
        parts.append(_Parts(flat, own, loose, known, rng, time.monotonic() + 0.8 * limit, few))
        return True

    try:
        done = _with_timeout(limit, work, default=False)
    except Exception:
        done = False
    if not done or not parts:
        blank = object.__new__(_Parts)
        blank.points, blank.far, blank.turned, blank.all = [], [], [], False
        return blank
    made = set(stands.values())
    for kind in (parts[0].points, parts[0].far, parts[0].turned):
        for k, point in enumerate(kind):
            kind[k] = {v: x for v, x in point.items() if v not in made}
    return parts[0]


def _has_no_value(expr: Any, point: Dict[Any, Any]) -> bool:
    """Whether an expression is undefined at a point, as 1/x at 0."""
    if isinstance(expr, (list, tuple)):
        return any(_has_no_value(e, point) for e in expr)
    try:
        return bool(expr.subs(point).has(sp.nan, sp.zoo, sp.oo, -sp.oo))
    except Exception:
        return False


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


class _NoRule(Exception):
    """The rules for sums and integrals of unnamed terms don't reach this step."""


class _Rules:
    """Sums, products and integrals of terms and functions known only by name, as `quodRules` in check.wl.

    Both sides are brought to one form by rules that hold for all such terms. A finite sum is taken apart term by term and written with
    its value up to each of its two ends, its index moved so that a term is plain a(i). An integral likewise, with parts integrated so
    that derivatives leave the first function. An integral is taken apart only over a finite range and where all that is known in it is
    continuous. Else, as for infinite ranges, it is used only whole, since its parts may not exist: f(x + 1) - f(x) over all x need not
    give 0. So "proved" holds wherever what is written exists. Where that shows nothing, sums are written out for a few whole numbers
    with random numbers for the terms.
    """

    IX = [sp.Dummy(f"ix{i}") for i in range(4)]
    LG = sp.Function("lg__")  # A logarithm in name only: products are kept as sums of these.

    def __init__(self, left: Any, right: Any, facts: Sequence[Any], rng: random.Random):
        self.rng = rng
        self.tokens: Dict[Any, Any] = {}  # Symbol -> (kinds, body, ends), or ("whole", kind, body, lo, hi).
        self.names: Dict[Any, Any] = {}
        self.raised: Dict[str, Tuple[str, int]] = {}  # Derivatives of functions, as functions of their own.
        self.powers: Dict[Any, Tuple[bool, Any]] = {}  # Symbol -> (is it positive, the logarithm).
        self.said = [f for fact in facts for f in _flatten_and(fact)]
        self.sides = [self.renamed(self.plain(e)) for e in (left, right)]
        if not any(self.is_call(c) for e in self.sides for b in _atoms_of(e, sp.Sum, sp.Integral, sp.Product) for c in b.function.atoms(sp.Function)):
            raise _NoRule
        self.free: Set[Any] = set().union(*(e.free_symbols for e in self.sides))
        self.heads = {c.func for e in self.sides for c in e.atoms(sp.Function) if self.is_call(c)}
        self.general = [self.about(f) for f in self.said]
        self.positive = {g[:2] for g in self.general if g and g[2] == "positive"}
        self.real = {g[:2] for g in self.general if g}
        # Limits of sums are whole numbers. One of which nothing more is said is taken to be at least 1.
        ends = [x for e in self.sides for b in _atoms_of(e, sp.Sum, sp.Product) for lim in b.limits for x in lim[1:]]
        bound = {v for e in self.sides for b in _atoms_of(e, sp.Sum, sp.Product, sp.Integral) for v in b.variables}
        self.usual = sorted(set().union(*(x.free_symbols for x in ends)) - bound, key=lambda s: s.name) if ends else []
        spoken = set().union(set(), *(f.free_symbols for f in self.said if isinstance(f, sp.core.relational.Relational)))
        self.whole_numbers = {s: sp.Dummy(s.name, integer=True, **({"positive": True} if s not in spoken else {
            k: True for k in ("positive", "nonnegative") if getattr(s, "is_" + k)})) for s in self.usual}
        self.gaps = []  # Whole numbers known to be 0 or more.
        for f in self.said:
            if isinstance(f, (sp.StrictGreaterThan, sp.GreaterThan, sp.StrictLessThan, sp.LessThan)) and f.free_symbols <= set(self.usual) and not f.atoms(sp.Function):
                gap = (f.gts - f.lts).subs(self.whole_numbers)
                if gap.is_integer:
                    self.gaps.append(sp.expand(gap - (1 if isinstance(f, (sp.StrictGreaterThan, sp.StrictLessThan)) else 0)))

    # Reading

    def is_call(self, e: Any) -> bool:
        return isinstance(e, sp.core.function.AppliedUndef) and e.func.__name__ not in ("lg__", "Element", "ForAll")

    def plain(self, e: Any) -> Any:
        """Derivatives of unnamed functions become functions of their own."""
        if not isinstance(e, sp.Basic) or isinstance(e, sp.MatrixBase) or _atoms_of(e, sp.Limit, sp.DiracDelta, sp.Heaviside, sp.Order):
            raise _NoRule
        if not e.args:
            return e
        if isinstance(e, sp.Subs) and len(e.variables) == 1:
            inner = self.plain(e.expr)
            if _atoms_of(inner, sp.Sum, sp.Integral, sp.Product):
                raise _NoRule
            return inner.xreplace({e.variables[0]: self.plain(e.point[0])})
        if isinstance(e, sp.Derivative):
            f = e.expr
            if isinstance(f, sp.core.function.AppliedUndef) and len(f.args) == 1 and len(e.variable_count) == 1 and e.variable_count[0][1].is_Integer:
                if f.args[0] == e.variable_count[0][0]:
                    base, order = self.raised.get(f.func.__name__, (f.func.__name__, 0))
                    return self.derived(base, order + int(e.variable_count[0][1]))(f.args[0])
            worked = e.doit()
            if isinstance(worked, sp.Derivative):
                raise _NoRule
            return self.plain(worked)
        return e.func(*[a if isinstance(a, sp.Tuple) and not isinstance(e, (sp.Sum, sp.Integral, sp.Product)) else self.plain(a) for a in e.args])

    def derived(self, base: str, order: int) -> Any:
        if order == 0:
            return sp.Function(base)
        name = f"{base}__d{order}"
        self.raised[name] = (base, order)
        return sp.Function(name)

    def renamed(self, e: Any) -> Any:
        """Every variable of a sum or an integral gets a name of its own."""
        if not e.args:
            return e
        if not isinstance(e, (sp.Sum, sp.Integral, sp.Product)):
            return e.func(*[self.renamed(a) for a in e.args])
        body, lims = self.renamed(e.function), []
        for lim in e.limits:
            if len(lim) != 3:
                raise _NoRule
            new = sp.Dummy("t")
            body = body.xreplace({lim[0]: new})
            lims = [(v, a.xreplace({lim[0]: new}), b.xreplace({lim[0]: new})) for v, a, b in lims]
            lims.append((new, self.renamed(lim[1]), self.renamed(lim[2])))
        return e.func(body, *lims)

    def about(self, fact: Any) -> Optional[Tuple[Any, int, str, bool]]:
        """What is said of p(i), where i stands for no value in the step, is said for every i."""
        over = None
        if isinstance(fact, sp.core.function.AppliedUndef) and fact.func.__name__ == "ForAll" and len(fact.args) == 2:
            over, fact = {fact.args[0]}, fact.args[1]
        calls = {c for c in fact.atoms(sp.core.function.AppliedUndef) if self.is_call(c)}
        if len(calls) != 1:
            return None
        call = calls.pop()
        if len(set(call.args)) != len(call.args) or not all(a.is_Symbol and (a in over if over is not None else a not in self.free) for a in call.args):
            return None
        if isinstance(fact, sp.core.function.AppliedUndef) and fact.func.__name__ == "Element" and fact.args[0] == call:
            kind = str(fact.args[1])
            return (call.func, len(call.args), "real" if kind == "Reals" else "positive", kind in ("Reals", "PositiveReals")) if kind in ("Reals", "PositiveReals", "PositiveIntegers") else None
        if isinstance(fact, (sp.StrictGreaterThan, sp.StrictLessThan)) and fact.gts == call and fact.lts.is_nonnegative:
            return call.func, len(call.args), "positive", fact.lts == 0
        return None

    # Tokens

    def token(self, key: Any) -> Any:
        if key not in self.names:
            self.names[key] = sp.Dummy(f"q{len(self.names)}")
            self.tokens[self.names[key]] = key
        return self.names[key]

    def has(self, e: Any, v: Any) -> bool:
        return any(s == v or s in self.tokens and any(self.has(x, v) for x in self.parts(s)) or s in self.powers and self.has(self.powers[s][1], v)
                   for s in e.free_symbols)

    def parts(self, s: Any) -> List[Any]:
        key = self.tokens[s]
        return list(key[2:]) if key[0] == "whole" else [key[1], *key[2]]

    def tokens_in(self, e: Any) -> List[Any]:
        return [s for s in e.free_symbols if s in self.tokens]

    def unusual(self, e: Any) -> bool:
        return any(s in self.powers or s in self.tokens and self.tokens[s][0] == "whole" for s in e.free_symbols)

    # Facts

    def infinite(self, *ends: Any) -> bool:
        return any(x.has(sp.oo, -sp.oo, sp.zoo, sp.nan) for x in ends)

    def long_enough(self, lo: Any, hi: Any) -> bool:
        size = sp.expand((hi - lo + 1).subs(self.whole_numbers))
        tries = [size] + [sp.expand(size - g) for g in self.gaps] + [sp.expand(size - g - h) for g, h in itertools.combinations(self.gaps, 2)]
        return any(t.is_nonnegative for t in tries)

    def is_positive(self, x: Any) -> bool:
        table = {c: sp.Dummy(positive=True) for c in x.atoms(sp.core.function.AppliedUndef) if (c.func, len(c.args)) in self.positive}
        return bool(x.xreplace(table).subs(self.whole_numbers).is_positive)

    def is_zero(self, e: Any) -> bool:
        e = sp.expand(e)
        for f in self.said:
            if isinstance(f, sp.Equality):
                for a, b in ((f.lhs, f.rhs), (f.rhs, f.lhs)):
                    if self.is_call(a) and b.is_number:
                        e = e.xreplace({a: b})
        return e == 0 or _with_timeout(2.0, lambda: sp.simplify(sp.expand(e)) == 0, default=False) is True

    def tame(self, e: Any, v: Any) -> bool:
        """Continuous wherever its unnamed functions are."""
        if e == v or not self.has(e, v) or e in self.tokens:
            return True
        if isinstance(e, (sp.Add, sp.Mul, sp.sin, sp.cos, sp.sinh, sp.cosh, sp.exp)) or self.is_call(e):
            return all(self.tame(a, v) for a in e.args)
        if isinstance(e, sp.Pow):
            return self.tame(e.exp, v) if not self.has(e.base, v) and e.base.is_positive else bool(e.exp.is_Integer and e.exp > 0) and self.tame(e.base, v)
        return False

    # The common form

    def form(self, e: Any) -> Any:
        if not e.args:
            return e
        if isinstance(e, (sp.Sum, sp.Integral, sp.Product)):
            body = self.form(e.function)
            for v, lo, hi in e.limits:
                body = self.one(type(e), body, v, sp.expand(self.form(lo)), sp.expand(self.form(hi)))
            return body
        if isinstance(e, sp.Piecewise):
            raise _NoRule  # It can only be written out.
        args = [self.form(a) for a in e.args]
        if isinstance(e, sp.log):
            return self.log_of(args[0])
        return self.joined(e.func(*args))

    def power(self, positive: bool, logs: Any) -> Any:
        s = sp.Dummy("power", positive=True if positive else None)
        self.powers[s] = (positive, sp.expand(logs))
        return s

    def joined(self, e: Any) -> Any:
        """Products of products are one, and so is a power of one."""
        out = []
        for t in sp.Add.make_args(sp.expand(e)):
            logs, sure, rest = sp.Integer(0), True, []
            for f in sp.Mul.make_args(t):
                b, k = f.as_base_exp()
                if b in self.powers and (k.is_Integer or self.powers[b][0] and k.is_real):
                    logs += k * self.powers[b][1]
                    sure = sure and self.powers[b][0]
                else:
                    rest.append(f)
            out.append(t if len(rest) == len(sp.Mul.make_args(t)) else sp.Mul(*rest) * self.power(sure, logs))
        return sp.Add(*out)

    def log_of(self, x: Any) -> Any:
        """The logarithm of a product of positive numbers is a sum."""
        out = []
        for f in sp.Mul.make_args(x):
            b, k = f.as_base_exp()
            if b in self.powers and self.powers[b][0] and k.is_real:
                out.append(k * self.powers[b][1])
            elif isinstance(f, sp.exp) and f.args[0].is_real:
                out.append(f.args[0])
            elif k.is_real and self.is_positive(b):
                out.append(k * self.LG(b))
            else:
                return sp.log(x)
        return sp.expand(sp.Add(*out))

    def one(self, kind: Any, b: Any, v: Any, lo: Any, hi: Any) -> Any:
        if kind is sp.Product:
            if self.infinite(lo, hi) or not self.long_enough(lo, hi):
                raise _NoRule
            logs, sure = self.log_of(b), True
            if logs == sp.log(b):
                logs, sure = sp.Integer(0), False
                for f in sp.Mul.make_args(b):
                    base, k = f.as_base_exp()
                    if base in self.powers and k.is_Integer:
                        logs += k * self.powers[base][1]
                    elif isinstance(f, sp.exp):
                        logs += f.args[0]
                    else:
                        logs += k * self.LG(base) if k.is_Integer else self.LG(f)
            return self.power(sure, self.one(sp.Sum, sp.expand(logs), v, lo, hi))
        if self.infinite(lo, hi) or (not self.long_enough(lo, hi) if kind is sp.Sum else not self.tame(b, v)):
            return self.whole(kind, b, v, lo, hi)
        return sp.expand(sp.Add(*[self.term(kind, t, v, lo, hi) for t in sp.Add.make_args(sp.expand(b))]))

    def term(self, kind: Any, t: Any, v: Any, lo: Any, hi: Any) -> Any:
        fs = sp.Mul.make_args(t)
        out = sp.Mul(*[f for f in fs if not self.has(f, v)])
        inside = sp.Mul(*[f for f in fs if self.has(f, v)])
        if inside == 1:
            return out * (hi - lo + (1 if kind is sp.Sum else 0))
        if self.unusual(inside) or any(self.has(end, v) for s in self.tokens_in(inside) for end in self.tokens[s][2]):
            raise _NoRule
        if not self.tokens_in(inside) and not any(self.is_call(c) or c.func == self.LG for c in inside.atoms(sp.Function)):
            work = (lambda: sp.summation(inside, (v, lo, hi))) if kind is sp.Sum else (lambda: sp.integrate(inside, (v, lo, hi)))
            found = _with_timeout(1.5, work)
            if isinstance(found, sp.Expr) and not found.has(sp.Sum, sp.Integral, sp.Piecewise, sp.nan, sp.zoo, sp.oo):
                return sp.expand(out * found)
            return out * self.make(kind, inside, v, lo, hi)
        new, total = sp.Dummy("t"), []
        # What holds a sum already keeps its variable, whose place in it is settled when the two are put together.
        nested = any(self.has(x, v) for s in self.tokens_in(inside) for x in self.parts(s))
        body, a, z = (self.put(inside, v, new), lo, hi) if nested else self.simplest(kind, inside, v, lo, hi)
        for x in sp.Add.make_args(sp.expand(body.xreplace({self.IX[0]: new}))):
            c = sp.Mul(*[f for f in sp.Mul.make_args(x) if not self.has(f, new)])
            total.append(c * self.make(kind, sp.Mul(*[f for f in sp.Mul.make_args(x) if self.has(f, new)]), new, a, z))
        return sp.expand(out * sp.Add(*total))

    def tidy(self, e: Any) -> Any:
        return e.replace(lambda c: isinstance(c, sp.core.function.AppliedUndef), lambda c: c.func(*[sp.expand(a) for a in c.args]))

    def moved(self, kind: Any, inside: Any, v: Any, lo: Any, hi: Any) -> List[Any]:
        """Forms of a sum or an integral in which an unnamed term has the variable itself as its argument."""
        u, forms = self.IX[0], []
        args = {a for c in inside.atoms(sp.core.function.AppliedUndef) if self.is_call(c) for a in c.args
                if self.has(a, v) and not any(self.is_call(x) for x in a.atoms(sp.Function)) and not self.tokens_in(a)}
        endless = self.infinite(lo, hi)
        for g in sorted(args, key=sp.default_sort_key):
            rate = sp.expand(sp.diff(g, v))
            rest = sp.expand(g - rate * v)
            if not self.has(rate, v) and not self.has(rest, v):
                if kind is sp.Sum and rate not in (1, -1) or endless and not (rate.is_positive or rate.is_negative) or rate == 0:
                    continue
                body = self.tidy(inside.xreplace({v: (u - rest) / rate})) / (1 if kind is sp.Sum else rate)

                def end(x: Any) -> Any:
                    return (x if rate.is_positive else -x) if self.infinite(x) else sp.expand(rate * x + rest)

                if kind is sp.Sum and rate == -1:
                    forms.append((body, end(hi), end(lo)))
                elif endless and rate.is_negative:
                    forms.append((-body, end(hi), end(lo)))
                else:
                    forms.append((body, end(lo), end(hi)))
            elif kind is sp.Integral and not endless and self.tame(g, v):
                swapped = inside.replace(lambda c: self.is_call(c) and g in c.args, lambda c: c.func(*[u if a == g else a for a in c.args]))
                body = _with_timeout(1.0, lambda: sp.simplify(swapped / rate).subs(g, u))
                if isinstance(body, sp.Expr) and not self.has(body, v):
                    forms.append((body, sp.expand(g.subs(v, lo)), sp.expand(g.subs(v, hi))))
        return forms

    def simplest(self, kind: Any, inside: Any, v: Any, lo: Any, hi: Any) -> Any:
        forms = [(sp.expand(b), a, z) for b, a, z in self.moved(kind, inside, v, lo, hi)]
        if not forms:
            return inside.xreplace({v: self.IX[0]}), lo, hi
        return min(forms, key=lambda f: (sp.count_ops(f[0]) + len(list(sp.preorder_traversal(f[0]))), sp.srepr(self.shown(f[0])), sp.default_sort_key(f[1])))

    def shown(self, e: Any) -> Any:
        """The same expression each time, whatever numbers the dummies have."""
        return e.xreplace({s: sp.Symbol(f"_{s.name}") for s in e.free_symbols if isinstance(s, sp.Dummy)})

    def put(self, e: Any, v: Any, x: Any) -> Any:
        table: Dict[Any, Any] = {v: x}
        for s in self.tokens_in(e):
            if any(self.has(y, v) for y in self.parts(s)):
                key = self.tokens[s]
                if key[0] == "whole":
                    raise _NoRule
                table[s] = self.token((key[0], self.put(key[1], v, x), tuple(self.put(end, v, x) for end in key[2])))
        return e.xreplace(table)

    def make(self, kind: Any, inside: Any, v: Any, lo: Any, hi: Any) -> Any:
        fs = sp.Mul.make_args(inside)
        pieces = [f for f in fs if self.tokens_in(f)]
        rest = sp.Mul(*[f for f in fs if not self.tokens_in(f)])
        if kind is sp.Integral and not pieces:
            parts = self.by_parts(rest, v)
            if parts is not None:
                return sp.expand(parts[0].subs(v, hi) - parts[0].subs(v, lo) + sp.Add(*[self.term(kind, t, v, lo, hi) for t in sp.Add.make_args(sp.expand(parts[1]))]))
        kinds, variables, ends, bodies = [kind.__name__], [v], [], []
        for piece in pieces:
            b, k = piece.as_base_exp()
            if b not in self.tokens or not (k.is_Integer and k > 0):
                raise _NoRule
            inner = self.tokens[b]
            for _ in range(int(k)):
                new = [sp.Dummy("t") for _ in inner[0]]
                kinds += inner[0]
                variables += new
                ends += inner[2]
                bodies.append(inner[1].xreplace(dict(zip(self.IX, new))))
        if len(variables) > 4:
            raise _NoRule
        everything = sp.Mul(rest, *bodies)

        def at(end: Any) -> Any:
            keys = []
            for order in itertools.permutations(range(len(variables))):
                all_ends = [end] + ends
                body = everything.xreplace({variables[i]: self.IX[j] for j, i in enumerate(order)})
                keys.append((tuple(kinds[i] for i in order), body, tuple(all_ends[i] for i in order)))
            return self.token(min(keys, key=lambda key: (key[0], sp.srepr(self.shown(key[1])), sp.srepr(self.shown(sp.Tuple(*key[2]))))))

        return at(hi) - at(sp.expand(lo - 1) if kind is sp.Sum else lo)

    def by_parts(self, body: Any, v: Any) -> Any:
        """(f, g) with the integrand equal to f' + g, where g has lower derivatives of the first function that can lose one."""
        found = []
        for f in sp.Mul.make_args(body):
            b, k = f.as_base_exp()
            if self.is_call(b) and b.args == (v,) and k.is_Integer and k > 0:
                base, order = self.raised.get(b.func.__name__, (b.func.__name__, 0))
                found.append((base, order, int(k), f))
        if not found:
            return None
        name = min(f[0] for f in found)
        mine = sorted((f for f in found if f[0] == name), key=lambda f: f[1])
        top = mine[-1]
        if top[1] < 1 or top[2] != 1:
            return None
        below = next((f for f in mine if f[1] == top[1] - 1), None)
        k = below[2] if below else 0
        rest = body / top[3] / (below[3] if below else 1)
        if rest.has(top[3]):
            return None
        base = self.derived(name, top[1] - 1)(v) ** (k + 1) / (k + 1)
        return base * rest, -base * self.plain(sp.diff(rest, v))

    def whole(self, kind: Any, b: Any, v: Any, lo: Any, hi: Any) -> Any:
        if self.tokens_in(b) or self.unusual(b):
            raise _NoRule
        body, a, z = self.simplest(kind, b, v, lo, hi)
        return self.token(("whole", kind.__name__, body, a, z))

    def grouped(self, e: Any) -> Any:
        """Whole ones over one range are put together, which needs no more than that each exists."""
        groups: Dict[Any, List[Any]] = {}
        rest = []
        for t in sp.Add.make_args(sp.expand(e)):
            mine = [s for s in self.tokens_in(t) if self.tokens[s][0] == "whole"]
            if not mine:
                rest.append(t)
                continue
            c = t / mine[0]
            if len(mine) > 1 or c.has(mine[0]):
                return e
            _, kind, body, lo, hi = self.tokens[mine[0]]
            groups.setdefault((kind, lo, hi), []).append((c * body, t))
        for (kind, lo, hi), found in groups.items():
            total = sp.expand(sp.Add(*[f[0] for f in found]))
            if not self.is_zero(total):
                ends = self.highest(total, lo, hi) if kind == "Integral" else None
                rest.append(sp.Add(*[f[1] for f in found]) if ends is None else ends)
        return sp.expand(sp.Add(*rest))

    def highest(self, total: Any, lo: Any, hi: Any) -> Any:
        """A total derivative gives the difference of its values at the ends, taken at an infinite end from a stated limit."""
        v = self.IX[0]
        if not self.tame(total, v):
            return None
        f, rest = sp.Integer(0), total
        for _ in range(4):
            left = []
            for t in sp.Add.make_args(sp.expand(rest)):
                parts = self.by_parts(t, v)
                left.append(t if parts is None else parts[1])
                f += 0 if parts is None else parts[0]
            rest = sp.expand(sp.Add(*left))
            if rest == 0:
                break
        if not self.is_zero(rest):
            return None

        def value(t: Any, end: Any) -> Any:
            if not self.infinite(end):
                return t.subs(v, end)
            c = sp.Mul(*[x for x in sp.Mul.make_args(t) if not self.has(x, v)])
            for fact in self.said:
                if isinstance(fact, sp.Equality):
                    for a, b in ((fact.lhs, fact.rhs), (fact.rhs, fact.lhs)):
                        if isinstance(a, sp.Limit) and a.args[2] == end and sp.expand(self.plain(a.args[0]).subs(a.args[1], v) - t / c) == 0:
                            return c * b
            return None

        values = [(value(t, hi), value(t, lo)) for t in sp.Add.make_args(sp.expand(f))]
        if any(x is None for pair in values for x in pair):
            return None
        return sp.Add(*[a - b for a, b in values])

    def closed(self, e: Any) -> Any:
        """Products written as such again."""
        table = {}
        for s in e.free_symbols:
            if s in self.powers:
                out = sp.Integer(1)
                for t in sp.Add.make_args(sp.expand(self.powers[s][1])):
                    logs = [f for f in sp.Mul.make_args(t) if f.func == self.LG]
                    c = t / logs[0] if len(logs) == 1 else None
                    out *= logs[0].args[0] ** c if c is not None and not c.has(self.LG) and not self.tokens_in(c) else sp.exp(t)
                table[s] = out
        return e.xreplace(table)

    def stepped(self, gap: Any) -> Any:
        """Ends that differ by a whole number: the terms between them are written out."""
        found: Dict[Any, List[Any]] = {}
        for s in self.tokens_in(gap):
            key = self.tokens[s]
            if key[0] == ("Sum",):
                found.setdefault(key[1], []).append(key[2][0])
        for body, ends in found.items():
            for end in ends:
                gaps = [(sp.expand(end - x), x) for x in ends]
                k, base = max(((g, x) for g, x in gaps if g.is_Integer), key=lambda p: p[0])
                if 0 < k <= 12:
                    more = [self.tidy(body.xreplace({self.IX[0]: base + j})) for j in range(1, int(k) + 1)]
                    gap = gap.xreplace({self.token((("Sum",), body, (end,))): self.token((("Sum",), body, (base,))) + sp.Add(*more)})
        return sp.expand(gap)

    def proved(self) -> bool:
        try:
            gap = sp.expand(self.closed(self.form(self.sides[0])) - self.closed(self.form(self.sides[1])))
            return self.is_zero(self.stepped(self.grouped(gap)))
        except _NoRule:
            return False

    # Sums written out

    def written(self) -> Optional[Dict[str, Any]]:
        """A point counts only where everything said of the terms and symbols in the step is seen to hold."""
        spoken = [f for f, g in zip(self.said, self.general) if not (g and g[3]) and (
            f.free_symbols & self.free or any(c.func in self.heads for c in f.atoms(sp.core.function.AppliedUndef)))]
        # A name such as Expectation may be no function of its arguments.
        if any(_atoms_of(e, sp.Integral) for e in self.sides) or any(len(h.__name__) > 3 and h.__name__[0].isupper() for h in self.heads):
            return None
        # A symbol that stands where a term has the variable of a sum is a whole number in the range of every sum.
        sums = [b for e in self.sides for b in _atoms_of(e, sp.Sum, sp.Product)]
        bound = {v for b in sums for v in b.variables}
        calls = [c for e in self.sides for c in e.atoms(sp.Function) if self.is_call(c)]
        slots = {(c.func, i) for c in calls for i, a in enumerate(c.args) if a.free_symbols & bound}
        spots = [a for c in calls for i, a in enumerate(c.args) if (c.func, i) in slots] + [
            x for e in self.sides for x in _atoms_of(e, sp.KroneckerDelta, sp.core.relational.Relational)]
        indices = sorted((set().union(set(), *(a.free_symbols for a in spots)) & self.free) - set(self.usual), key=lambda s: s.name)
        inside = [lim[1:] for b in sums for lim in b.limits if not (lim[1].free_symbols | lim[2].free_symbols) & bound]
        others = sorted(self.free - set(self.usual) - set(indices), key=lambda s: s.name)
        sizes = list(dict.fromkeys(tuple(2 + (t * (2 * i + 1) + i * (1 + t // 4)) % 4 for i in range(len(self.usual))) for t in range(8)))
        if indices:
            placed = []
            for t, size in enumerate(sizes):
                env = dict(zip(self.usual, map(sp.Integer, size)))
                lo, hi = max(x[0].subs(env) for x in inside), min(x[1].subs(env) for x in inside)
                if lo.is_Integer and hi.is_Integer and lo <= hi:
                    placed.append(size + tuple(int(lo) + (t + 1 + 2 * k) % int(hi - lo + 1) for k in range(len(indices))))
            sizes = placed
        whole = self.usual + indices
        alone = [f for f in spoken if f.free_symbols <= set(whole) and not any(self.is_call(c) for c in f.atoms(sp.Function))]
        sizes = [size for size in sizes if not any(self.value(f, dict(zip(whole, map(sp.Integer, size))), {}, None) is sp.false for f in alone)]
        if not sizes:
            return None
        agree, used, backwards, mixed = 0, [], False, False
        for signed in (False, True):
            if signed and not (self.heads and all((c.func, len(c.args)) in self.real for e in self.sides for c in e.atoms(sp.core.function.AppliedUndef) if self.is_call(c))
                               and all(s.is_real for s in others)):
                may_differ = False
            else:
                may_differ = True
            # Two negative terms can hide a sign, so signs are drawn several times. So are the numbers where the context leaves few sizes.
            for size in [s for s in sizes for _ in range(6 if signed else -(-8 // len(sizes)))]:
                for _ in range(20):
                    env = dict(zip(whole, map(sp.Integer, size)))
                    sign = (lambda: self.rng.choice((1, -1))) if signed else (lambda: 1)
                    env.update({s: sp.Rational(self.rng.randint(1, 40), 10) * (1 if s.is_positive else sign()) for s in others})
                    terms: Dict[Any, Any] = {}
                    try:
                        values = [self.value(e, env, terms, sign) for e in self.sides]
                        said = [self.value(f, env, terms, sign) for f in spoken]
                    except _Backwards:
                        backwards = True
                        break
                    if any(x is sp.false for x in said):
                        continue
                    if any(x is not sp.true for x in said):
                        return None
                    both = [sp.N(x, 30) for x in values]
                    if not all(x.is_number and x.is_finite for x in both):
                        if signed:
                            break
                        return None
                    if abs(both[0] - both[1]) <= sp.Float("1e-15") * (max(abs(both[0]), abs(both[1])) + sp.Float("1e-3")):
                        agree += 1
                        mixed = mixed or signed or all((c.func, len(c.args)) in self.positive for c in terms)
                        used.append(size)
                        break
                    if not may_differ:
                        return None
                    return {"differs": (list(env.items()) + sorted(terms.items(), key=lambda p: sp.default_sort_key(p[0])), both)}
        if backwards or agree < 4 or set(used) != set(sizes):
            return None
        return {"agrees": agree, "sizes": [list(zip(self.usual, size)) for size in dict.fromkeys(u[:len(self.usual)] for u in used)], "only": "" if mixed else "positive"}

    def value(self, e: Any, env: Dict[Any, Any], terms: Dict[Any, Any], sign: Any) -> Any:
        if e in env:
            return env[e]
        if not e.args:
            return e
        if isinstance(e, (sp.Sum, sp.Product)):
            def run(k: int, env: Dict[Any, Any]) -> Any:
                if k < 0:
                    return self.value(e.function, env, terms, sign)
                v, lo, hi = e.limits[k]
                lo, hi = self.value(lo, env, terms, sign), self.value(hi, env, terms, sign)
                if not (lo.is_Integer and hi.is_Integer) or hi - lo > 40:
                    raise _NoRule
                if hi < lo - 1:
                    raise _Backwards
                each = [run(k - 1, {**env, v: sp.Integer(i)}) for i in range(int(lo), int(hi) + 1)]
                return sp.Add(*each) if isinstance(e, sp.Sum) else sp.Mul(*each)
            return run(len(e.limits) - 1, env)
        if isinstance(e, sp.Implies):
            # Where it does not apply, what it says needs no value.
            when = self.value(e.args[0], env, terms, sign)
            return sp.true if when is sp.false else sp.Implies(when, self.value(e.args[1], env, terms, sign))
        if isinstance(e, sp.core.function.AppliedUndef) and e.func.__name__ == "Element":
            x, kind = self.value(e.args[0], env, terms, sign), str(e.args[1])
            sorts = {"Reals": x.is_real, "Integers": x.is_integer, "Rationals": x.is_rational, "Complexes": x.is_complex, "PositiveReals": x.is_positive,
                     "PositiveIntegers": bool(x.is_integer and x > 0), "NonNegativeReals": x.is_nonnegative, "NonNegativeIntegers": bool(x.is_integer and x >= 0)}
            return sp.true if sorts.get(kind) is True else sp.false if sorts.get(kind) is False else e
        args = [self.value(a, env, terms, sign) for a in e.args]
        if self.is_call(e):
            call = e.func(*args)
            if e.func.__name__ in self.raised or not all(a.is_Integer for a in args) or len(terms) > 80:
                raise _NoRule
            if call not in terms:
                terms[call] = sp.Rational(self.rng.randint(1, 40), 10) * (1 if (e.func, len(args)) in self.positive else sign())
            return terms[call]
        return e.func(*args)


class _Backwards(Exception):
    """A sum that would run backwards means nothing."""


def _by_rules(left: Any, right: Any, facts: Sequence[Any], rng: random.Random) -> Optional[Dict[str, Any]]:
    """{"proved": True}, {"differs": (values, sides)}, {"agrees": points, "sizes": ...} or None."""
    try:
        rules = _Rules(left, right, facts, rng)
        return {"proved": True} if rules.proved() else rules.written()
    except (_NoRule, _Backwards):
        return None


def _by_slopes(diff: Any, parts: Sequence[Any]) -> bool:
    """Whether a difference is zero once the slopes that the facts give are put in, as p'[x] in D[x p[x], x]."""
    given = [(a, b) for p in parts if isinstance(p, sp.Equality) for a, b in ((p.lhs, p.rhs), (p.rhs, p.lhs))
             if isinstance(a, sp.Derivative) and isinstance(a.expr, sp.core.function.AppliedUndef) and not (hasattr(b, "has") and b.has(a))]
    if not given:
        return False
    for _ in range(3):
        for a, b in given:
            diff = diff.subs(a, b).doit()
        if sp.expand(diff) == 0:
            return True
    return sp.simplify(diff) == 0


def _evolved(left: Any, right: Any, parts: Sequence[Any]) -> Tuple[Any, Any, List[Any]]:
    """The sides and the facts with an equation of motion such as D[p[x, t], t] == ... used up. The state at one time can be any, and the
    equation then says how it goes on, so it limits nothing that has no slope in t."""
    rest = list(parts)
    for part in parts:
        if not isinstance(part, sp.Equality):
            continue
        for slope, value in ((part.lhs, part.rhs), (part.rhs, part.lhs)):
            if not isinstance(slope, sp.Derivative) or len(slope.variable_count) != 1 or slope.variable_count[0][1] != 1 or not isinstance(slope.expr, sp.core.function.AppliedUndef):
                continue
            t = slope.variable_count[0][0]
            others = [e.subs(slope, value) if hasattr(e, "subs") else e for e in [left, right, *[p for p in rest if p is not part]]]
            if not any(t in {v for v, _ in d.variable_count} for e in [value, *others] if hasattr(e, "atoms") for d in e.atoms(sp.Derivative)):
                left, right, rest = others[0], others[1], [p for p in others[2:] if p is not sp.true]
                break
    return left, right, rest


def _by_example(left: Any, right: Any, parts: Sequence[Any], assump_map: Dict[str, Dict[str, Any]], rng: random.Random) -> Optional[Dict[str, Any]]:
    """Simple functions in place of the unnamed ones for which two sides with derivatives differ, or None. An equation among the facts
    must hold for these functions everywhere, and every other fact at the point."""
    undefined = sp.core.function.AppliedUndef
    left, right, parts = _evolved(left, right, parts)

    def by_name(d: Any) -> Any:
        """The slope of f at g(x), with a letter in place of g(x), so that both can be put in."""
        body, at = d.expr, []
        counts = []
        for v, n in d.variable_count:
            if not isinstance(v, sp.Symbol):
                letter = sp.Dummy("u")
                body = body.xreplace({v: letter})
                at.append((letter, v))
                v = letter
            counts.append((v, n))
        return sp.Subs(sp.Derivative(body, *counts), *zip(*at)) if at else d

    left, right = [e.replace(lambda n: isinstance(n, sp.Derivative), by_name) if hasattr(e, "replace") else e for e in (left, right)]
    applied = {f for e in [left, right, *parts] if hasattr(e, "atoms") for f in e.atoms(undefined) if f.func.__name__ != "Element"}
    kinds = {(f.func, len(f.args)) for f in applied}
    if not kinds or len({k for k, _ in kinds}) != len(kinds) or any(f.func.__name__ == "ForAll" for f in applied):
        return None
    # Only the paper's own functions can be chosen freely, and only numbers in place of numbers.
    if any(k.__name__ in wl.BUILTIN_FUNCS | _MAT_HEADS for k, _ in kinds) or any(re.search(r"\b(?:Matrices|Vectors)\b", str(p)) for p in parts):
        return None
    names = _free_vars([left, right, *[p for p in parts if hasattr(p, "atoms")]])

    def chosen(arity: int, constant: bool) -> Tuple[List[Any], Any]:
        xs = [sp.Dummy(f"x{i}") for i in range(arity)]
        if constant:
            return xs, sp.Integer(rng.randint(1, 4))
        body = sp.Integer(rng.randint(1, 4)) + sum(rng.choice((1, 2, 3)) * x for x in xs) + sum(rng.choice((1, 2)) * a * b for a, b in itertools.combinations_with_replacement(xs, 2))
        return xs, body

    for attempt in range(8):
        table = {f: chosen(n, attempt % 4 == 3) for f, n in sorted(kinds, key=str)}

        def put(e: Any) -> Any:
            if not hasattr(e, "replace"):
                return e
            return e.replace(lambda n: isinstance(n, undefined) and n.func in table,
                             lambda n: table[n.func][1].subs(dict(zip(table[n.func][0], n.args)), simultaneous=True)).doit()

        try:
            facts = [put(p) for p in parts]
            told = [p for p, q in zip(facts, parts) if isinstance(q, sp.Equality) and q.atoms(undefined) and p is not sp.true]
            somewhere = _draw_point(names, assump_map, rng)
            if any(p is sp.false or _eval_pred(p, somewhere) is not True or sp.simplify(p.lhs - p.rhs) != 0 for p in told):
                continue
            sides = [put(left), put(right)]
            for _ in range(4):
                point = _draw_point(names, assump_map, rng)
                if not all(p is sp.true or _eval_pred(p, point) is True for p in facts):
                    continue
                values = [_eval_numeric(e, point) for e in sides]
                if None not in values and _compare_numeric(*values) is False:
                    return {"functions": [(f(*xs), body) for f, (xs, body) in table.items()], "applied": applied, "point": point, "values": values}
        except (TypeError, ValueError, AttributeError, ZeroDivisionError):
            continue
    return None


class _NoSize(Exception):
    """The step can't be worked out for small sizes."""


class _Small:
    """A step with sums, products, tables or matrices up to a size that is only a letter, worked out for a few small sizes with random
    numbers and matrices for the rest, as `quodSmall` in check.wl. It works on the code itself, with the definitions put in. A test counts
    only where everything that is said is seen to hold."""

    signed, drawn, turn = False, 0, 0
    LISTS = {"Sum", "Product", "Table"}
    signed, drawn, turn = False, 0, 0
    PLAIN: Dict[str, Any] = {
        "Abs": abs, "Exp": cmath.exp, "Sin": cmath.sin, "Cos": cmath.cos, "Tan": cmath.tan, "Sinh": cmath.sinh, "Cosh": cmath.cosh, "Tanh": cmath.tanh,
        "Conjugate": lambda x: x.conjugate(), "Re": lambda x: complex(x).real, "Im": lambda x: complex(x).imag, "Sqrt": cmath.sqrt,
    }

    def __init__(self, sides: Sequence[Any], facts: Sequence[Any], running: Set[str], rng: random.Random, seconds: float):
        self.rng, self.running, self.until = rng, running, time.monotonic() + seconds
        self.sides = list(sides)
        self.facts = [q for f in facts for p in _and_parts(f) for q in self.each(p)]
        self.positive_only: List[Any] = []
        self.swap()
        whole = wl.Lst(tuple(self.sides))
        self.bound = self.counters(whole)
        self.matrices: Dict[str, Tuple[Any, Any, bool]] = {}
        for f in self.facts:
            if self.is_head(f, {"Element"}) and self.is_head(f.args[1], {"Matrices"}) and isinstance(f.args[1].args[0], wl.Lst) and len(f.args[1].args[0].items) == 2:
                over = f.args[0].args if self.is_head(f.args[0], {"Alternatives"}) else (f.args[0],)
                for m in over:
                    if isinstance(m, wl.Sym) and wl._ast_contains_sym(whole, m.name):
                        self.matrices[m.name] = (*f.args[1].args[0].items, len(f.args[1].args) > 1 and f.args[1].args[1] == wl.Sym("Reals"))
            elif any(self.is_head(n, {"Vectors"}) for n in _ast_walk(f)):
                raise _NoSize
        ends = [x for n in _ast_walk(whole) if self.is_head(n, self.LISTS) for a in n.args[1:] if isinstance(a, wl.Lst) for x in (a.items[1:] or a.items)]
        ends += [n.args[-1] for n in _ast_walk(whole) if self.is_head(n, {"MatrixPower", "IdentityMatrix"})]
        ends += [x for rows, cols, _ in self.matrices.values() for x in (rows, cols)]
        limits = set().union(set(), *(_names_of(x) for x in ends)) - self.bound
        if not limits:
            raise _NoSize
        counted = {n for f in self.facts if self.is_head(f, {"Element"}) and f.args[1] in (wl.Sym("Integers"), wl.Sym("PositiveIntegers"), wl.Sym("NonNegativeIntegers")) for n in _names_of(f.args[0])}
        self.heads = {self.head_of(n) for part in (whole, wl.Lst(tuple(self.positive_only))) for n in _ast_walk(part)} - {None}
        letters = (_names_of(whole) | _names_of(wl.Lst(tuple(self.positive_only)))) - self.bound - self.heads
        # Wolfram's own functions and numbers, such as EvenQ or EulerGamma, begin like this. They are no unknowns.
        if any(re.match(r"(?!WL_)[A-Z][A-Za-z]|[DNO]$", n) for n in self.heads | letters | self.bound):
            raise _NoSize
        # A letter that a counter is compared with is a place among its values.
        places = {x for n in _ast_walk(whole) if self.is_head(n, {"KroneckerDelta", "DiscreteDelta", "Equal", "Unequal"}) and _names_of(n) & self.bound for x in _names_of(n)}
        self.sizes = sorted(limits | (letters & (counted | places)))
        if len(self.sizes) > 4 or set(self.sizes) & (set(self.matrices) | self.heads):
            raise _NoSize
        self.scalars = sorted(letters - set(self.sizes) - set(self.matrices))
        on_sizes = [f for f in self.facts if _names_of(f) and _names_of(f) <= set(self.sizes)]

        def fits(values: Sequence[int]) -> bool:
            self.start(dict(zip(self.sizes, values)), "positive")
            return all(self.value(f, {}) is True for f in on_sizes)

        self.stated: Dict[str, Optional[str]] = {}

        # For each size its first values, each with the others as small as they may be.
        allowed = sorted((t for t in itertools.product(range(1, 5), repeat=len(self.sizes)) if fits(t)), key=sum)
        first = [next((t for t in allowed if t[i] == k), None) for k in range(1, 5 if len(self.sizes) == 1 else 4) for i in range(len(self.sizes))]
        self.tuples = list(dict.fromkeys(t for t in first if t))
        for i, name in enumerate(self.sizes):
            top = max((t[i] for t in self.tuples), default=0)
            if name in limits and top < 3 and any(fits(t[:i] + (k,) + t[i:]) for k in range(top + 1, 13) for t in itertools.product(range(1, 5), repeat=len(self.sizes) - 1)):
                raise _NoSize
        about = self.heads | set(self.scalars) | set(self.matrices)
        self.facts = [f for f in self.facts if f not in on_sizes and not (self.is_head(f, {"Element"}) and self.is_head(f.args[1], {"Matrices"}))
                      and (_names_of(f) & about or _names_of(f) & set(self.sizes) and not any(self.head_of(n) for n in _ast_walk(f)))]
        self.stated = {}
        for x in self.heads | set(self.scalars):
            kinds = {n.args[1].name for f in self.facts for n in _ast_walk(f) if self.is_head(n, {"Element"}) and isinstance(n.args[1], wl.Sym) and x in _names_of(n.args[0])}
            if kinds & {"Integers", "PositiveIntegers", "NonNegativeIntegers"}:
                self.stated[x] = "integer"
                continue
            order = [f.args if f.head.name.startswith("Greater") else f.args[::-1] for f in self.facts if self.is_head(f, {"Less", "LessEqual", "Greater", "GreaterEqual"})]
            at = [(parts, next((i for i, p in enumerate(parts) if p == wl.Sym(x) or self.head_of(p) == x), None)) for parts in order]
            if any(i is not None and any(isinstance(p, wl.Num) and not p.raw.startswith("-") for p in parts[i + 1:]) for parts, i in at):
                self.stated[x] = "positive"
            else:
                self.stated[x] = "complex" if "Complexes" in kinds else "real" if "Reals" in kinds or any(i is not None for _, i in at) else "positive" if kinds else None
        self.open = [x for x, kind in self.stated.items() if kind is None]

    @staticmethod
    def is_head(node: Any, names: Set[str]) -> bool:
        return isinstance(node, wl.Call) and isinstance(node.head, wl.Sym) and node.head.name in names

    def each(self, fact: Any) -> List[Any]:
        if self.is_head(fact, {"Element"}) and (isinstance(fact.args[0], wl.Lst) or self.is_head(fact.args[0], {"Alternatives"})):
            return [wl.Call(fact.head, (x, *fact.args[1:])) for x in (fact.args[0].items if isinstance(fact.args[0], wl.Lst) else fact.args[0].args)]
        return [fact]

    def counters(self, whole: Any) -> Set[str]:
        return {a.items[0].name for n in _ast_walk(whole) if self.is_head(n, self.LISTS) for a in n.args[1:]
                if isinstance(a, wl.Lst) and len(a.items) > 1 and isinstance(a.items[0], wl.Sym)}

    def head_of(self, node: Any) -> Optional[str]:
        """The name of a term or function that is known only by name."""
        if not isinstance(node, wl.Call) or not isinstance(node.head, wl.Sym):
            return None
        if node.head.name == "Subscript" and isinstance(node.args[0], wl.Sym) and node.args[0].name in self.running:
            return node.args[0].name
        return node.head.name if _names_of(node.head) else None

    def swap(self) -> None:
        """A relation that is given for a whole expression in the step, as |psi|^2 == ..., is put in for it. One for x[i] with a counter i
        is said of every i."""
        whole = wl.Lst(tuple(self.sides))
        for f in list(self.facts):
            if not (self.is_head(f, {"Equal"}) and len(f.args) == 2 and isinstance(f.args[0], wl.Call)):
                continue
            a, b = f.args
            if not _names_of(a) or _names_of(a) & self.counters(whole) or wl._ast_contains_node(b, a) or not wl._ast_contains_node(whole, a):
                continue
            squared = self.is_head(a, {"Abs"}) or self.is_head(a, {"Power"}) and self.is_head(a.args[0], {"Abs"}) and a.args[1] == wl.Num("2")
            of = (a if a.head == wl.Sym("Abs") else a.args[0]).args[0] if squared else a
            if not (self.head_of(of) or isinstance(of, wl.Sym)):
                raise _NoSize
            if squared:
                self.positive_only.append(b)  # Values for it have to exist.

            def put(n: Any) -> Any:
                if n == a:
                    return b
                if isinstance(n, wl.Call):
                    return wl.Call(put(n.head), tuple(put(x) for x in n.args))
                return wl.Lst(tuple(put(x) for x in n.items)) if isinstance(n, wl.Lst) else n

            self.sides = [put(e) for e in self.sides]
            whole = wl.Lst(tuple(self.sides))
            self.facts.remove(f)
            # It is free to take them only where nothing else in the step speaks of the same function or number.
            if (self.head_of(of) or of.name) in _names_of(whole):
                raise _NoSize

    # Values

    def number(self, kind: str) -> Any:
        if kind == "integer":
            return self.rng.randint(1, 6)
        size = self.rng.randint(1, 400) / 100
        if kind == "positive":
            return size
        # Signs drawn at random might leave out the ones that matter, as two negative numbers in a logarithm of a product. So first all are
        # negative, then every other one, then the rest, and after that they are random.
        self.signed, self.drawn = True, self.drawn + 1
        size *= {1: -1, 2: (-1) ** self.drawn, 3: -(-1) ** self.drawn}.get(self.turn) or self.rng.choice((1, -1))
        return size if kind == "real" else complex(size, self.rng.randint(1, 400) / 100 * self.rng.choice((1, -1)))

    def kind_of(self, name: str) -> str:
        if self.stated.get(name) == "integer":
            return "integer"
        if self.round == "positive":
            return "positive"
        return self.stated.get(name) or ("positive" if self.round == "stated" else self.round)

    def start(self, size: Dict[str, int], kind: str) -> None:
        self.round, self.terms = kind, {}
        self.env: Dict[str, Any] = dict(size)
        self.largest = 0.0

    def draw(self) -> None:
        self.env.update({x: self.number(self.kind_of(x)) for x in self.scalars})
        for m, (rows, cols, real) in self.matrices.items():
            shape = self.value(rows, {}), self.value(cols, {})
            if not all(isinstance(k, int) and 0 < k <= 16 for k in shape):
                raise _NoSize
            kind = "positive" if self.round == "positive" else "real" if real else "complex"
            self.env[m] = np.array([[self.number(kind) for _ in range(shape[1])] for _ in range(shape[0])])

    def runs(self, ranges: Sequence[Any], env: Dict[str, Any]) -> Iterable[Dict[str, Any]]:
        if not ranges:
            yield env
            return
        first = ranges[0]
        if not isinstance(first, wl.Lst) or not 1 <= len(first.items) <= 3:
            raise _NoSize
        name = first.items[0].name if len(first.items) > 1 and isinstance(first.items[0], wl.Sym) else None
        if len(first.items) > 1 and name is None:
            raise _NoSize
        ends = [self.value(x, env) for x in (first.items[1:] if name else first.items)]
        lo, hi = (1, ends[0]) if len(ends) == 1 else ends
        if not isinstance(lo, int) or not isinstance(hi, int) or hi - lo > 300:
            raise _NoSize
        for k in range(lo, hi + 1):
            yield from self.runs(ranges[1:], {**env, name: k} if name else env)

    def table(self, body: Any, ranges: Sequence[Any], env: Dict[str, Any]) -> List[Any]:
        if not ranges:
            return self.value(body, env)
        return [self.table(body, ranges[1:], e) for e in self.runs(ranges[:1], env)]

    def value(self, node: Any, env: Dict[str, Any]) -> Any:
        if time.monotonic() > self.until:
            raise _NoSize
        if isinstance(node, wl.Num):
            return int(node.raw) if node.raw.lstrip("-").isdigit() else float(node.raw.replace("*^", "e"))
        if isinstance(node, wl.Lst):
            return [self.value(x, env) for x in node.items]
        if isinstance(node, wl.Sym):
            known = {"Pi": math.pi, "E": math.e, "I": 1j, "True": True, "False": False}
            if node.name in env:
                return env[node.name]
            if node.name in self.env:
                return self.env[node.name]
            if node.name in known:
                return known[node.name]
            raise _NoSize
        if not isinstance(node, wl.Call) or not isinstance(node.head, wl.Sym):
            raise _NoSize
        h, args, name = node.head.name, node.args, self.head_of(node)
        if name is not None:
            key = (name, *(self.value(a, env) for a in (args[1:] if h == "Subscript" else args)))
            if any(not isinstance(a, (int, float, complex)) for a in key[1:]):
                raise _NoSize
            if key not in self.terms:
                self.terms[key] = self.number(self.kind_of(name))
            return self.terms[key]
        if h in ("Sum", "Product"):
            total: Any = 0 if h == "Sum" else 1
            for e in self.runs(args[1:], env):
                each = self.value(args[0], e)
                self.added(each)
                total = total + each if h == "Sum" else total * each
            return total
        if h == "Table":
            return self.table(args[0], args[1:], env)
        if h == "If" and len(args) == 3:
            return self.value(args[1 if self.value(args[0], env) is True else 2], env)
        if h == "Piecewise" and args and isinstance(args[0], wl.Lst):
            for pair in args[0].items:
                if self.value(pair.items[1], env) is True:
                    return self.value(pair.items[0], env)
            return self.value(args[1], env) if len(args) > 1 else 0
        if h == "Implies":
            return not self.value(args[0], env) or self.value(args[1], env)
        if h == "Element":
            return self.belongs(self.value(args[0], env), args[1])
        if h == "Apply" and len(args) == 2 and isinstance(args[0], wl.Sym):
            return self.work(args[0].name, self.value(args[1], env))
        return self.work(h, [self.value(a, env) for a in args])

    def belongs(self, x: Any, kind: Any) -> bool:
        if not isinstance(kind, wl.Sym) or not isinstance(x, (int, float, complex)):
            raise _NoSize
        real = not isinstance(x, complex) or x.imag == 0
        size = complex(x).real
        whole = real and size == int(size)
        table = {"Complexes": True, "Reals": real, "Integers": whole, "PositiveReals": real and size > 0, "NonNegativeReals": real and size >= 0, "NegativeReals": real and size < 0,
                 "NonPositiveReals": real and size <= 0, "PositiveIntegers": whole and size > 0, "NonNegativeIntegers": whole and size >= 0}
        if kind.name not in table:
            raise _NoSize
        return table[kind.name]

    def added(self, *terms: Any) -> None:
        """The largest number that went into a sum, against which its rounding is judged."""
        self.largest = max([self.largest, *(float(np.max(np.abs(np.array(t, dtype=complex)))) for t in terms if np.size(t))])

    def work(self, h: str, x: List[Any]) -> Any:
        def is_matrix(v: Any) -> bool:
            return isinstance(v, (list, np.ndarray))

        lists = any(map(is_matrix, x))
        if h in ("Plus", "Times"):
            if lists:
                x = [np.array(v) if is_matrix(v) else v for v in x]
                shapes = {v.shape for v in x if isinstance(v, np.ndarray)}
                if len(shapes) != 1 or h == "Times" and sum(isinstance(v, np.ndarray) for v in x) > 1 or h == "Plus" and not all(isinstance(v, np.ndarray) for v in x):
                    raise _NoSize  # Wolfram adds and multiplies these entry by entry, which is hardly meant.
            if h == "Plus":
                self.added(*x)
            total = x[0]
            for v in x[1:]:
                total = total + v if h == "Plus" else total * v
            return total
        if h in ("Dot", "Tr", "Det", "Total", "MatrixPower", "Inverse"):
            self.added(x[0])
        if h == "Dot":
            total = np.array(x[0])
            for v in x[1:]:
                total = total @ np.array(v)
            return total if getattr(total, "ndim", 0) else complex(total)
        if h == "KroneckerProduct":
            total = np.array(x[0])
            for v in x[1:]:
                total = np.kron(total, np.array(v))
                if total.size > 70000:
                    raise _NoSize
            return total
        if h in ("Tr", "Det", "Transpose", "ConjugateTranspose", "Inverse") and len(x) == 1 and is_matrix(x[0]):
            m = np.array(x[0])
            if m.ndim != 2:
                raise _NoSize
            return {"Tr": lambda: complex(np.trace(m)), "Det": lambda: complex(np.linalg.det(m)), "Transpose": lambda: m.T, "ConjugateTranspose": lambda: m.conj().T,
                    "Inverse": lambda: np.linalg.inv(m)}[h]()
        if h == "MatrixPower" and len(x) == 2 and isinstance(x[1], int):
            return np.linalg.matrix_power(np.array(x[0], dtype=complex), x[1])
        if h == "IdentityMatrix" and len(x) == 1 and isinstance(x[0], int) and x[0] <= 256:
            return np.eye(x[0], dtype=int)
        if h == "IntegerDigits" and all(isinstance(v, int) for v in x) and len(x) in (2, 3) and x[1] > 1 and x[0] >= 0:
            digits, left = [], x[0]
            while left or not digits:
                digits.insert(0, left % x[1])
                left //= x[1]
            return digits if len(x) == 2 else ([0] * x[2] + digits)[-x[2]:]
        if h == "Part" and isinstance(x[0], (list, np.ndarray)):
            out = x[0]
            for k in x[1:]:
                if not isinstance(k, int) or not 1 <= k <= len(out):
                    raise _NoSize
                out = out[k - 1]
            return out
        if h == "Flatten" and len(x) == 1 and isinstance(x[0], list):
            flat = lambda v: [z for y in v for z in flat(y)] if isinstance(v, list) else [v]
            return flat(x[0])
        if h == "Total" and len(x) == 1 and is_matrix(x[0]):
            return sum(x[0][1:], x[0][0])
        if lists:
            raise _NoSize
        if h == "Power":
            if x[0] == 0 and not (complex(x[1]).real > 0):
                raise _NoSize
            return x[0] ** x[1] if isinstance(x[0], int) and isinstance(x[1], int) and x[1] >= 0 else (complex(x[0]) ** x[1] if x[0] != 0 else 0)
        if h == "Divide":
            return x[0] // x[1] if isinstance(x[0], int) and isinstance(x[1], int) and x[1] and x[0] % x[1] == 0 else x[0] / x[1]
        if h == "Log" and len(x) in (1, 2):
            return cmath.log(x[0]) if len(x) == 1 else cmath.log(x[1]) / cmath.log(x[0])
        if h in self.PLAIN and len(x) == 1:
            return self.PLAIN[h](x[0])
        if h == "Mod" and len(x) == 2 and all(isinstance(v, int) for v in x) and x[1]:
            return x[0] % x[1]
        if h == "Factorial" and isinstance(x[0], int) and 0 <= x[0] < 100:
            return math.factorial(x[0])
        if h == "Binomial" and all(isinstance(v, int) and v >= 0 for v in x):
            return math.comb(*x)
        if h == "KroneckerDelta" and x:
            return int(all(v == x[0] for v in x)) if len(x) > 1 else int(x[0] == 0)
        if h in ("And", "Or"):
            return all(x) if h == "And" else any(x)
        if h == "Not":
            return not x[0]
        if h == "Equal":
            return all(abs(v - x[0]) <= 1e-9 * (1 + abs(v)) for v in x)
        if h == "Unequal":
            return all(a != b for a, b in itertools.combinations(x, 2))
        if h in ("Less", "LessEqual", "Greater", "GreaterEqual") and not any(isinstance(v, complex) and v.imag != 0 for v in x):
            real = [complex(v).real for v in x]
            test = {"Less": operator.lt, "LessEqual": operator.le, "Greater": operator.gt, "GreaterEqual": operator.ge}[h]
            return all(test(a, b) for a, b in zip(real, real[1:]))
        raise _NoSize

    def holds(self, fact: Any) -> bool:
        """Said of p[i] with an i that stands for no value in the step, it is said of every i."""
        inner = {a.items[0].name for n in _ast_walk(fact) if self.is_head(n, self.LISTS) for a in n.args[1:] if isinstance(a, wl.Lst) and isinstance(a.items[0], wl.Sym)}
        free = _names_of(fact) - inner - self.heads - set(self.env)
        if not free:
            return self.value(fact, {}) is True
        calls = {n for n in _ast_walk(fact) if self.head_of(n) in self.heads and _names_of(n) & free}
        if len(calls) != 1:
            raise _NoSize
        call = next(iter(calls))
        places = call.args[1:] if call.head == wl.Sym("Subscript") else call.args
        if not all(isinstance(p, wl.Sym) and p.name in free for p in places) or len({p.name for p in places}) != len(places) or len(places) != len(free):
            raise _NoSize
        return all(self.value(fact, dict(zip((p.name for p in places), key[1:]))) is True for key in list(self.terms)
                   if key[0] == self.head_of(call) and len(key) == len(places) + 1)

    def run(self) -> Optional[Dict[str, Any]]:
        agree, used, only, unsure = 0, set(), "", False
        # Where the context does not say what a quantity is, the step has to hold for real numbers of either sign, or it stays open.
        for kind in ("positive", "stated") + (("complex", "real") if self.open else ()):
            if kind == "real" and not only:
                break
            self.signed = False
            for size in self.tuples:
                for turn in range(1, 6):
                    if turn > 2 and not self.signed:
                        break
                    for attempt in range(40):
                        self.turn, self.drawn = turn if attempt < 8 else 0, 0
                        self.start(dict(zip(self.sizes, size)), kind)
                        self.draw()
                        try:
                            left, right = (self.value(e, {}) for e in self.sides)
                            there = [complex(self.value(e, {})) for e in self.positive_only]
                            if not all(self.holds(f) for f in self.facts):
                                continue
                            left, right = np.array(left, dtype=complex), np.array(right, dtype=complex)
                        except (ZeroDivisionError, OverflowError, ValueError, TypeError, np.linalg.LinAlgError):
                            continue  # As where two terms that have to differ were drawn alike.
                        if left.shape != right.shape:
                            raise _NoSize
                        if not (np.isfinite(left).all() and np.isfinite(right).all()):
                            continue
                        scale, gap = max(abs(left).max(), abs(right).max()), abs(left - right).max()
                        if gap == 0 or gap <= 1e-9 * scale:
                            agree += 1
                            used.add(size)
                        elif gap <= 1e-11 * self.largest:
                            unsure = True  # Large terms that cancel leave their rounding.
                        elif kind == "complex":
                            only = "real"
                        elif kind == "real":
                            return None
                        elif not all(abs(v.imag) <= 1e-12 * abs(v) and v.real >= 0 for v in there):
                            raise _NoSize
                        else:
                            return {"differs": (left, right)}
                        break
        if unsure or agree < 4 or used != set(self.tuples):
            return None
        return {"agrees": agree, "only": only}


def _small_sizes(sides: Sequence[Any], facts: Sequence[Any], running: Set[str], rng: random.Random, seconds: float) -> Optional[Tuple[_Small, Dict[str, Any]]]:
    if np is None or seconds <= 0:
        return None
    try:
        test = _Small(sides, facts, running, rng, seconds)
        found = test.run()
        return (test, found) if found else None
    except (_NoSize, ArithmeticError, ValueError, TypeError, IndexError, AttributeError):
        return None


class _NoFields(Exception):
    """The components of a field can't be written out here."""


_FIELD_HEADS: Set[str] = {"Grad", "Div", "Curl", "Laplacian"}
_BOUND_HEADS: Set[str] = {"Integrate", "NIntegrate", "Sum", "NSum", "Product", "NProduct", "Limit", "Table"}


def _head_name(node: Any) -> str:
    return node.head.name if isinstance(node, wl.Call) and isinstance(node.head, wl.Sym) else ""


class _Fields:
    """Grad, Div, Curl and Laplacian of fields, written out in components for one size of the space.

    A vector is a tuple of ASTs here, a matrix a tuple of those, and every other AST a number. Array[x, n] and names declared as vectors
    or matrices get components such as Subscript[x, 1], and so do the functions that stand where only a vector can."""

    def __init__(self, dim: Any, size: int, vectors: Dict[Any, Any], matrices: Dict[Any, Any], given: Sequence[Any]):
        self.dim, self.size = dim, size
        self.vectors, self.matrices, self.given = vectors, matrices, given
        self.fields: Set[Any] = {v.head for v in vectors if isinstance(v, wl.Call) and v.head != wl.Sym("Subscript")}
        self.dropped = False  # Something said of a matrix is not carried over, so what differs may not count.
        self.real: Set[Any] = set()

    def sized(self, node: Any) -> Any:
        if node == self.dim:
            return wl.Num(str(self.size))
        if isinstance(node, wl.Call):
            return wl.Call(self.sized(node.head), tuple(self.sized(a) for a in node.args))
        return wl.Lst(tuple(self.sized(a) for a in node.items)) if isinstance(node, wl.Lst) else node

    @staticmethod
    def part(name: Any, *index: int) -> Any:
        more = tuple(wl.Num(str(i)) for i in index)
        if _head_name(name) == "Subscript":
            return wl.Call(name.head, name.args + more)
        return wl.Call(wl.Sym("Subscript"), (name,) + more)

    def length(self, node: Any) -> int:
        at = self.sized(node)
        if not isinstance(at, wl.Num) or not at.raw.isdigit() or int(at.raw) != self.size:
            raise _NoFields()
        return self.size

    def vector(self, name: Any) -> Tuple[Any, ...]:
        self.length(self.vectors[name][0])
        out = tuple(self.part(name, i + 1) for i in range(self.size))
        if self.vectors[name][1]:
            self.real |= set(out)
        return out

    def matrix(self, name: Any) -> Tuple[Any, ...]:
        shape, real = self.matrices[name]
        if not isinstance(shape, wl.Lst) or len(shape.items) != 2:
            raise _NoFields()
        for s in shape.items:
            self.length(s)
        said = {_head_name(p) for p in self.given if isinstance(p, wl.Call) and p.args == (name,)}
        n = range(self.size)
        even = "SymmetricMatrixQ" in said or real and "HermitianMatrixQ" in said
        rows = [[self.part(name, min(i, j) + 1, max(i, j) + 1) if even else self.part(name, i + 1, j + 1) for j in n] for i in n]
        if real:
            self.real |= {x for row in rows for x in row}
        zero = wl.Num("0")
        if "DiagonalMatrixQ" in said:
            rows = [[rows[i][j] if i == j else zero for j in n] for i in n]
        if "AntisymmetricMatrixQ" in said:
            rows = [[zero if i == j else rows[i][j] if i < j else self.times(wl.Num("-1"), rows[j][i]) for j in n] for i in n]
        if said - {"DiagonalMatrixQ", "SymmetricMatrixQ", "AntisymmetricMatrixQ", "HermitianMatrixQ" if real else ""}:
            self.dropped = True
        return tuple(tuple(row) for row in rows)

    # Arithmetic of components.

    @staticmethod
    def plus(terms: Sequence[Any]) -> Any:
        return terms[0] if len(terms) == 1 else wl.Call(wl.Sym("Plus"), tuple(terms))

    @staticmethod
    def times(*factors: Any) -> Any:
        return wl.Call(wl.Sym("Times"), tuple(factors))

    def each(self, fn: Any, value: Any) -> Any:
        return tuple(self.each(fn, v) for v in value) if isinstance(value, tuple) else fn(value)

    def added(self, values: Sequence[Any]) -> Any:
        if not any(isinstance(v, tuple) for v in values):
            return self.plus(values)
        values = [v for v in values if v != wl.Num("0")]
        if not all(isinstance(v, tuple) for v in values) or len({len(v) for v in values}) != 1:
            raise _NoFields()
        return tuple(self.added(vs) for vs in zip(*values))

    def dotted(self, a: Any, b: Any) -> Any:
        if not isinstance(a, tuple) or not isinstance(b, tuple):
            raise _NoFields()
        if isinstance(a[0], tuple):
            return tuple(self.dotted(row, b) for row in a)
        if len(a) != len(b):
            raise _NoFields()
        if isinstance(b[0], tuple):
            return tuple(self.dotted(a, column) for column in zip(*b))
        return self.plus([self.times(x, y) for x, y in zip(a, b)])

    def slope(self, node: Any, x: Any) -> Any:
        return wl.Call(wl.Sym("D"), (node, x))

    def divergence(self, value: Any, xs: Sequence[Any]) -> Any:
        if not isinstance(value, tuple):
            raise _NoFields()
        if isinstance(value[0], tuple):
            return tuple(self.divergence(row, xs) for row in value)
        if len(value) != len(xs):
            raise _NoFields()
        return self.plus([self.slope(v, x) for v, x in zip(value, xs)])

    # Reading an AST.

    def point(self, node: Any) -> Tuple[Any, ...]:
        xs = self.read(node)
        if not isinstance(xs, tuple) or any(isinstance(x, tuple) for x in xs):
            raise _NoFields()
        return xs

    def arguments(self, nodes: Sequence[Any]) -> Tuple[Any, ...]:
        """A field of the point is a function of its coordinates."""
        out: List[Any] = []
        for node in nodes:
            if _head_name(node) == "Apply" and len(node.args) == 2 and node.args[0] == wl.Sym("Sequence"):
                out.extend(self.point(node.args[1]))
                continue
            value = self.read(node)
            if isinstance(value, tuple) and any(isinstance(v, tuple) for v in value):
                raise _NoFields()
            out.extend(value if isinstance(value, tuple) else [value])
        return tuple(out)

    def read(self, node: Any) -> Any:
        if node in self.vectors and not (isinstance(node, wl.Call) and node.head in self.fields):
            return self.vector(node)
        if node in self.matrices:
            return self.matrix(node)
        if isinstance(node, wl.Lst):
            return tuple(self.read(a) for a in node.items)
        if node == self.dim:
            return wl.Num(str(self.size))
        if not isinstance(node, wl.Call):
            return node
        h, args = _head_name(node), node.args
        if h == "Subscript":
            return node
        if h == "Array" and len(args) == 2:
            self.length(args[1])
            return tuple(self.part(args[0], i + 1) for i in range(self.size))
        if h == "Plus":
            return self.added([self.read(a) for a in args])
        if h == "Times":
            values = [self.read(a) for a in args]
            lists = [v for v in values if isinstance(v, tuple)]
            if len(lists) > 1:
                raise _NoFields()
            rest = [v for v in values if not isinstance(v, tuple)]
            return self.each(lambda v: self.times(*rest, v), lists[0]) if lists else self.times(*values)
        if h == "Divide":
            top, below = self.read(args[0]), self.read(args[1])
            if isinstance(below, tuple):
                raise _NoFields()
            return self.each(lambda v: wl.Call(node.head, (v, below)), top)
        if h == "Dot":
            values = [self.read(a) for a in args]
            out = values[0]
            for v in values[1:]:
                out = self.dotted(out, v)
            return out
        if h == "Grad" and len(args) == 2:
            xs = self.point(args[1])
            return self.each(lambda v: tuple(self.slope(v, x) for x in xs), self.read(args[0]))
        if h == "Div" and len(args) == 2:
            return self.divergence(self.read(args[0]), self.point(args[1]))
        if h == "Laplacian" and len(args) == 2:
            xs = self.point(args[1])
            return self.each(lambda v: self.plus([self.slope(self.slope(v, x), x) for x in xs]), self.read(args[0]))
        if h == "Curl" and len(args) == 2:
            v, xs = self.read(args[0]), self.point(args[1])
            if len(xs) != 3 or not isinstance(v, tuple) or len(v) != 3 or any(isinstance(c, tuple) for c in v):
                raise _NoFields()
            return tuple(self.plus([self.slope(v[k], xs[j]), self.times(wl.Num("-1"), self.slope(v[j], xs[k]))]) for j, k in ((1, 2), (2, 0), (0, 1)))
        if h == "Cross" and len(args) == 2:
            a, b = self.read(args[0]), self.read(args[1])
            if not all(isinstance(v, tuple) and len(v) == 3 and not isinstance(v[0], tuple) for v in (a, b)):
                raise _NoFields()
            return tuple(self.plus([self.times(a[j], b[k]), self.times(wl.Num("-1"), a[k], b[j])]) for j, k in ((1, 2), (2, 0), (0, 1)))
        if h == "Norm" and len(args) == 1:
            v = self.read(args[0])
            if not isinstance(v, tuple) or isinstance(v[0], tuple):
                raise _NoFields()
            squares = [wl.Call(wl.Sym("Power"), (wl.Call(wl.Sym("Abs"), (c,)), wl.Num("2"))) for c in v]
            return wl.Call(wl.Sym("Sqrt"), (self.plus(squares),))
        if h in ("Tr", "Transpose") and len(args) == 1:
            m = self.read(args[0])
            if not isinstance(m, tuple) or not isinstance(m[0], tuple):
                raise _NoFields()
            return self.plus([m[i][i] for i in range(len(m))]) if h == "Tr" else tuple(zip(*m))
        if h == "IdentityMatrix" and len(args) == 1:
            n = range(self.length(args[0]))
            return tuple(tuple(wl.Num("1" if i == j else "0") for j in n) for i in n)
        if h == "Part" and len(args) == 2 and isinstance(args[1], wl.Num) and args[1].raw.isdigit():
            v = self.read(args[0])
            if not isinstance(v, tuple) or not 1 <= int(args[1].raw) <= len(v):
                raise _NoFields()
            return v[int(args[1].raw) - 1]
        if h == "D" and len(args) >= 2:
            return self.each(lambda v: wl.Call(node.head, (v,) + args[1:]), self.read(args[0]))
        if h in _BOUND_HEADS:
            body = self.read(args[0])
            return self.each(lambda v: wl.Call(node.head, (v,) + tuple(self.sized(a) for a in args[1:])), body)
        if h == "Equal" and len(args) == 2:
            pairs = self.pairs(args[0], args[1])
            both = tuple(wl.Call(node.head, p) for p in pairs)
            return both[0] if len(both) == 1 else wl.Call(wl.Sym("And"), both)
        if h in wl.BUILTIN_FUNCS or h in _ALL_MAT_OP_HEADS:
            values = [self.read(a) for a in args]
            if any(isinstance(v, tuple) for v in values):
                raise _NoFields()
            return wl.Call(node.head, tuple(values))
        # A function known only by name, with a component for each direction where it is a field of vectors.
        inside = self.arguments(args)
        if node.head in self.fields:
            return tuple(wl.Call(self.part(node.head, i + 1), inside) for i in range(self.size))
        return wl.Call(node.head, inside)

    def pairs(self, left: Any, right: Any) -> List[Tuple[Any, Any]]:
        """The components of two sides, one by one. A plain 0 opposite a vector is the zero vector."""
        a, b = self.read(left), self.read(right)

        def flat(v: Any) -> List[Any]:
            return [x for part in v for x in flat(part)] if isinstance(v, tuple) else [v]

        def shape(v: Any) -> Any:
            return tuple(shape(x) for x in v) if isinstance(v, tuple) else None

        zero = wl.Num("0")
        if shape(a) != shape(b):
            if a == zero:
                a = self.each(lambda _: zero, b)
            elif b == zero:
                b = self.each(lambda _: zero, a)
            else:
                raise _NoFields()
        return list(zip(flat(a), flat(b)))

    # Which functions are fields of vectors.

    def _unnamed(self, node: Any) -> bool:
        if not isinstance(node, wl.Call) or _head_name(node) == "Subscript" or node in self.matrices or node in self.vectors:
            return False
        return isinstance(node.head, wl.Call) and _head_name(node.head) == "Subscript" or _head_name(node) not in wl.BUILTIN_FUNCS | _FIELD_HEADS | _ALL_MAT_OP_HEADS | {"", "Array", "Cross", "Norm"}

    def _vectorish(self, node: Any) -> bool:
        h = _head_name(node)
        return isinstance(node, wl.Lst) or node in self.vectors or h in ("Grad", "Curl", "Array", "Cross") or self._unnamed(node) and node.head in self.fields \
            or h in ("Plus", "Times", "Divide") and any(self._vectorish(a) for a in node.args) \
            or h == "Dot" and self._matrixish(node.args[0]) and not self._matrixish(node.args[-1])

    def _matrixish(self, node: Any) -> bool:
        return node in self.matrices or _head_name(node) in ("Transpose", "IdentityMatrix") \
            or _head_name(node) in ("Plus", "Times", "Divide", "Dot") and all(self._matrixish(a) for a in node.args if not isinstance(a, wl.Num))

    def find_fields(self, asts: Sequence[Any]) -> None:
        scalars: Set[Any] = set()
        whole = [n for a in asts for n in _ast_walk(a)]
        for n in whole:
            h = _head_name(n)
            if h == "Grad" and n.args and self._unnamed(n.args[0]):
                scalars.add(n.args[0].head)
            elif h in ("Log", "Exp", "Sqrt", "Power", "Less", "Greater", "LessEqual", "GreaterEqual"):
                scalars |= {a.head for a in n.args if self._unnamed(a)}
        scalars -= self.fields

        def need(node: Any) -> None:
            h = _head_name(node)
            if self._unnamed(node):
                if node.head not in scalars:
                    self.fields.add(node.head)
            elif h == "Plus":
                for a in node.args:
                    need(a)
            elif h in ("Times", "Divide") and not self._vectorish(node):
                inside = [a for a in (node.args if h == "Times" else node.args[:1]) if not isinstance(a, wl.Num)]
                may = [a for a in inside if self._unnamed(a) and a.head not in scalars or _head_name(a) in ("Times", "Divide", "Plus")]
                if len(may) == 1:
                    need(may[0])

        for _ in range(3):
            for n in whole:
                h = _head_name(n)
                if h in ("Div", "Curl") and n.args:
                    need(n.args[0])
                elif h == "Dot":
                    for a in n.args:
                        if not self._matrixish(a):
                            need(a)


def _in_components(definitions: Sequence[str], assumptions: Sequence[str], steps: Sequence[Dict[str, Any]], deadline: float) -> Dict[int, Dict[str, Any]]:
    """The answers for the steps with Grad, Div, Curl or Laplacian, checked component by component. Where the dimension is a letter they
    are checked with 1, 2 and 3 in its place. Steps whose components can't be written out are left to the ordinary check."""
    if not any(op + "[" in code for op in _FIELD_HEADS | {"Array"} for code in list(definitions) + [str(v) for s in steps for v in s.values()]):
        return {}
    try:
        rules = [r for r in (wl.parse_rule_ast(c) for c in definitions) if r is not None and not wl.says_nothing(r)]
        if any(r.index for r in rules) or wl.rules_are_circular(rules):
            return {}
    except wl.WLParseError:
        return {}
    given: List[Any] = []
    lost = False
    for code in assumptions:
        try:
            given.extend(_and_parts(wl.substitute_ast(wl.parse_wl(code), rules)))
        except wl.WLParseError:
            lost = True
    vectors: Dict[Any, Any] = {}
    matrices: Dict[Any, Any] = {}
    for p in given:
        if _head_name(p) == "Element" and len(p.args) == 2 and _head_name(p.args[1]) in ("Vectors", "Matrices") and p.args[1].args:
            named = p.args[0].args if _head_name(p.args[0]) == "Alternatives" else p.args[0].items if isinstance(p.args[0], wl.Lst) else (p.args[0],)
            for name in named:
                (vectors if _head_name(p.args[1]) == "Vectors" else matrices)[name] = (p.args[1].args[0], wl.Sym("Reals") in p.args[1].args[1:])
    out: Dict[int, Dict[str, Any]] = {}
    for index, st in enumerate(steps):
        if st.get("tolerance") is not None or time.monotonic() > deadline:
            continue
        try:
            share = (deadline - time.monotonic()) / (len(steps) - index)
            answer = _one_in_components(st, rules, given, lost, vectors, matrices, time.monotonic() + share)
        except (_NoFields, wl.WLParseError):
            continue
        if answer is not None:
            out[index] = answer
    return out


def _one_in_components(st: Dict[str, Any], rules: Sequence[wl.Rule], given: Sequence[Any], lost: bool, vectors: Dict[Any, Any],
                       matrices: Dict[Any, Any], deadline: float) -> Optional[Dict[str, Any]]:
    raw = [wl.parse_wl(st[k]) for k in ("left", "right") if st.get(k)]
    if st.get("claim"):
        claim = wl.parse_wl(st["claim"])
        if _head_name(claim) != "Equal" or len(claim.args) != 2 or raw:
            return None
        raw = list(claim.args)
    if len(raw) != 2:
        return None
    sides = [wl.substitute_ast(a, rules) for a in raw]
    told = [p for e in st.get("equations") or [] for p in _and_parts(wl.substitute_ast(wl.parse_wl(e), rules))]
    if not any(_ast_has_head(a, _FIELD_HEADS | {"Array"}) for a in sides):
        return None
    given = list(given) + told
    spaces = {n if _head_name(n) == "Array" else n.args[1] for a in sides + given for n in _ast_walk(a)
              if _head_name(n) in _FIELD_HEADS | {"Array"} and len(n.args) == 2}
    dims = set()
    for space in spaces:
        if isinstance(space, wl.Lst):
            dims.add(wl.Num(str(len(space.items))))
        elif _head_name(space) == "Array" and len(space.args) == 2:
            dims.add(space.args[1])
        elif space in vectors:
            dims.add(vectors[space][0])
        else:
            return None
    if len(dims) != 1:
        return None
    dim = dims.pop()
    free = isinstance(dim, wl.Sym)
    if not free and not (isinstance(dim, wl.Num) and dim.raw in ("1", "2", "3", "4")):
        return None
    only_dim = [p for p in given if free and _head_name(p) != "Element" and _names_of(p) == {dim.name}]

    def fits(k: int) -> bool:
        probe = wl.WLContext()
        for p in only_dim:
            try:
                if probe.to_sympy(wl._replace_ast(p, {dim.name: wl.Num(str(k))})) in (sp.false, False):
                    return False
            except Exception:
                return False
        return True

    curl = any(_ast_has_head(a, {"Curl", "Cross"}) for a in sides + given)
    sizes = [k for k in ((3,) if curl else (1, 2, 3)) if fits(k)] if free else [int(dim.raw)]
    # A curl needs three dimensions, and an assumption can leave no other size: then these are all there are.
    whole = not free or curl or not any(fits(k) for k in range(4, 13))
    if not sizes:
        return None

    answers: List[Tuple[int, List[Dict[str, Any]]]] = []
    for n, k in enumerate(sizes):
        at = _Fields(dim, k, vectors, matrices, given)
        at.find_fields(sides + given)
        pairs = at.pairs(*sides)
        facts: List[Any] = []
        unread = lost
        for p in given:
            if p in only_dim or _head_name(p) in _MAT_PRED_MAP:
                continue
            if _head_name(p) == "Element" and len(p.args) == 2:
                kind = p.args[1]
                # A class of functions, as in "p is smooth", is taken for granted.
                if p.args[0] == dim or isinstance(kind, wl.Call):
                    continue
            try:
                facts.extend(_and_parts(at.read(p)))
            except _NoFields:
                unread = True
        facts += [wl.Call(wl.Sym("Element"), (x, wl.Sym("Reals"))) for x in sorted(at.real, key=str)]
        share = time.monotonic() + max(0.5, deadline - time.monotonic()) / (len(sizes) - n)
        got = _run_single_pass([], facts, [{"left": a, "right": b} for a, b in pairs], share)
        for a in got:
            if a["tag"] == "SAME_TEXT" and raw[0] != raw[1]:
                a["tag"] = "VERIFIED"
        if unread or at.dropped:
            for a in got:
                if a["tag"] in _FAILING:
                    a["tag"] = "INCONCLUSIVE"
        answers.append((k, got))
        if any(a["tag"] in _FAILING for a in got):
            break

    passing = ("VERIFIED", "BY_DEFINITION", "BY_ASSUMPTION", "NUMERIC_OK")
    every = [(k, a) for k, got in answers for a in got]
    open_ones = [(k, a) for k, a in every if a["tag"] not in passing]
    if open_ones:
        order = ("COUNTEREXAMPLE", "FALSE", "FAILS_AT", "NOT_FOR_ALL")
        k, best = min(open_ones, key=lambda e: order.index(e[1]["tag"]) if e[1]["tag"] in order else len(order))
    else:
        k, best = next((e for e in every if e[1]["tag"] == "NUMERIC_OK"), None) or next((e for e in every if e[1]["tag"] == "VERIFIED"), every[-1])
        if sides[0] == sides[1] and raw[0] != raw[1]:
            best = {**best, "tag": "BY_DEFINITION"}
    probe = wl.WLContext()
    return {**best, "dimension": 0 if whole else k, "dimensionTeX": probe.format_latex(probe.to_sympy(dim)),
            "dimensions": [] if whole or open_ones else sizes}


class _NoMotion(Exception):
    """The slope of a matrix that depends on time can't be written out here."""


class _Motion:
    """Matrices known as functions, as rho[t], in place of which plain names stand here. D is worked out by the rules for products,
    traces and transposes, with rho' a further matrix, or what an equation of motion among the facts says it is."""

    KEPT = {"HermitianMatrixQ", "AntihermitianMatrixQ", "SymmetricMatrixQ", "AntisymmetricMatrixQ", "DiagonalMatrixQ"}

    def __init__(self, declared: Dict[Any, Any], given: Sequence[Any]):
        self.declared = declared  # The heads of the matrix functions, with the set that each was said to be in.
        self.named: Dict[Any, Tuple[Any, Tuple[Any, ...], int]] = {}  # Each name used here: the function, its arguments, how often it was differentiated.
        self.laws: Dict[Tuple[Any, Any], Any] = {}
        self.given = [p for p in given if not self.law(p)]

    def is_matrix(self, node: Any) -> bool:
        return isinstance(node, wl.Call) and node.head in self.declared

    def law(self, p: Any) -> bool:
        """True for D[rho[t], t] == ..., which then says what rho' is."""
        if _head_name(p) != "Equal" or len(p.args) != 2:
            return False
        for a, b in (p.args, p.args[::-1]):
            a = self.primed(a)
            if _head_name(a) == "D" and len(a.args) == 2 and self.is_matrix(a.args[0]) and a.args[0].args == (a.args[1],) \
                    and isinstance(a.args[1], wl.Sym) and not _ast_has_head(b, {"D", "Derivative"}) and (a.args[0].head, a.args[1]) not in self.laws:
                self.laws[a.args[0].head, a.args[1]] = b
                return True
        return False

    @staticmethod
    def primed(node: Any) -> Any:
        """rho'[t] as D[rho[t], t]."""
        if isinstance(node, wl.Call) and isinstance(node.head, wl.Call) and isinstance(node.head.head, wl.Call) and _head_name(node.head.head) == "Derivative" \
                and node.head.head.args == (wl.Num("1"),) and len(node.args) == 1 and isinstance(node.args[0], wl.Sym):
            return wl.Call(wl.Sym("D"), (wl.Call(node.head.args[0], node.args), node.args[0]))
        return node

    def name(self, node: Any, order: int = 0) -> Any:
        head, more = node.head, ()
        same = sorted({args for _, (h, args, _) in self.named.items() if h == head} | {node.args}, key=lambda a: a != node.args)
        for known, what in self.named.items():
            if what == (head, node.args, order):
                return known
        # Values at two times are two matrices.
        mark = "" if len(same) == 1 else "at" + str(len(same))
        base = head.args[0] if isinstance(head, wl.Call) else head
        if not isinstance(base, wl.Sym):
            raise _NoMotion()
        base = wl.Sym(base.name + mark + "prime" * order)
        out = wl.Call(head.head, (base,) + head.args[1:]) if isinstance(head, wl.Call) else base
        self.named[out] = (head, node.args, order)
        return out

    def read(self, node: Any) -> Any:
        node = self.primed(node)
        if self.is_matrix(node):
            return self.name(node)
        if isinstance(node, wl.Lst):
            return wl.Lst(tuple(self.read(a) for a in node.items))
        if not isinstance(node, wl.Call):
            return node
        h = _head_name(node)
        if h == "Subscript":
            return node
        if h in _BOUND_HEADS or h in _NC_HEADS or h in ("Function", "Derivative", "Apply"):
            if self.mentions(node):
                raise _NoMotion()
            return node
        if h == "D" and self.of_matrices(node):
            out = node.args[0]
            for spec in node.args[1:]:
                t, times = (spec.items[0], spec.items[1]) if isinstance(spec, wl.Lst) and len(spec.items) == 2 else (spec, wl.Num("1"))
                if not isinstance(t, wl.Sym) or not isinstance(times, wl.Num) or times.raw not in ("1", "2", "3"):
                    raise _NoMotion()
                for _ in range(int(times.raw)):
                    out = self.slope(out, t)
            return self.read(out)
        return wl.Call(node.head if isinstance(node.head, wl.Sym) else self.read(node.head), tuple(self.read(a) for a in node.args))

    def mentions(self, node: Any) -> bool:
        return any(self.is_matrix(n) or n in self.declared or n in self.named for n in _ast_walk(node))

    def of_matrices(self, node: Any) -> bool:
        return self.mentions(node.args[0]) or _ast_has_head(node.args[0], _MAT_HEADS)

    def moves(self, node: Any, t: Any) -> bool:
        return any(n == t or n in self.named and t in self.named[n][1] for n in _ast_walk(node))

    def slope(self, node: Any, t: Any) -> Any:
        """D[node, t] with the matrices still written as functions."""
        node = self.primed(node)
        times, dot = wl.Sym("Times"), wl.Sym("Dot")
        zero = wl.Num("0")
        if not self.moves(node, t):
            return zero
        if self.is_matrix(node) or node in self.named:
            head, args, order = self.named.get(node) or (node.head, node.args, 0)
            if args != (t,):
                raise _NoMotion()
            return self.laws.get((head, t)) if order == 0 and (head, t) in self.laws else self.name(wl.Call(head, args), order + 1)
        if not self.mentions(node) and not _ast_has_head(node, _MAT_HEADS):
            return wl.Call(wl.Sym("D"), (node, t))
        if not isinstance(node, wl.Call):
            raise _NoMotion()
        h, args = _head_name(node), node.args

        def product(head: Any) -> Any:
            terms = []
            for i, a in enumerate(args):
                s = self.slope(a, t)
                if s != zero:
                    terms.append(wl.Call(head, args[:i] + (s,) + args[i + 1:]))
            return _Fields.plus(terms) if terms else zero

        if h == "Plus":
            terms = [s for s in (self.slope(a, t) for a in args) if s != zero]
            return _Fields.plus(terms) if terms else zero
        if h == "Times":
            return product(times)
        if h == "Dot":
            return product(dot)
        if h == "KroneckerProduct":
            return product(node.head)
        if h == "Divide" and not self.moves(args[1], t):
            return wl.Call(node.head, (self.slope(args[0], t), args[1]))
        if h in ("Tr", "Transpose", "ConjugateTranspose", "Conjugate", "Re", "Im") and len(args) == 1:
            return wl.Call(node.head, (self.slope(args[0], t),))
        if h == "MatrixPower" and len(args) == 2 and isinstance(args[1], wl.Num) and args[1].raw.isdigit() and 1 <= int(args[1].raw) <= 6:
            return self.slope(wl.Call(dot, (args[0],) * int(args[1].raw)), t) if args[1].raw != "1" else self.slope(args[0], t)
        if h == "Inverse" and len(args) == 1:
            return wl.Call(times, (wl.Num("-1"), wl.Call(dot, (node, self.slope(args[0], t), node))))
        if h == "MatrixExp" and len(args) == 1:
            # A number that depends on t times one fixed matrix, which its exponential commutes with.
            factors, todo = [], [args[0]]
            while todo:
                a = todo.pop(0)
                if _head_name(a) == "Times":
                    todo = list(a.args) + todo
                elif _head_name(a) == "Divide":
                    todo = [a.args[0]] + todo
                    factors.append(wl.Call(a.head, (wl.Num("1"), a.args[1])))
                else:
                    factors.append(a)
            if factors.count(t) == 1 and not any(self.moves(a, t) for a in factors if a != t):
                rest = tuple(a for a in factors if a != t)
                return wl.Call(dot, (rest[0] if len(rest) == 1 else wl.Call(times, rest), node))
        if h == "Power" and len(args) == 2 and not self.moves(args[1], t):
            less = wl.Call(wl.Sym("Plus"), (args[1], wl.Num("-1")))
            return wl.Call(times, (args[1], wl.Call(node.head, (args[0], less)), self.slope(args[0], t)))
        raise _NoMotion()

    def facts(self) -> Tuple[List[Any], bool]:
        """What is said, of these names. True where the slopes are limited by more than could be carried over."""
        out: List[Any] = []
        short = False
        plain = [p for p in self.given if self.mentions(p)]
        for p in self.given:
            if p not in plain:
                out.append(p)
        slopes = any(order for _, _, order in self.named.values())
        for p in plain:
            h = _head_name(p)
            about = p.args[0] if isinstance(p, wl.Call) and p.args else None
            if h == "Element" and len(p.args) == 2:
                continue
            if h in _MAT_PRED_MAP and self.is_matrix(about) and len(about.args) == 1 and isinstance(about.args[0], wl.Sym):
                # Said of every time.
                kept = h if h in self.KEPT else "HermitianMatrixQ" if h.startswith("Positive") else None
                for name, (head, args, order) in list(self.named.items()):
                    if head == about.head and order == 0:
                        out.append(wl.Call(p.head, (name,)))
                    elif head == about.head and kept:
                        out.append(wl.Call(wl.Sym(kept), (name,)))
                law = self.laws.get((about.head, about.args[0]))
                if law is not None and kept:
                    out.append(wl.Call(wl.Sym(kept), (self.read(law),)))
                short = short or kept is None or h not in self.KEPT and slopes
                continue
            if h == "Equal" and len(p.args) == 2 and _head_name(about) == "Tr" and self.is_matrix(about.args[0]) and isinstance(p.args[1], wl.Num):
                inner = about.args[0]
                for name, (head, args, order) in list(self.named.items()):
                    if head == inner.head:
                        out.append(wl.Call(p.head, (wl.Call(about.head, (name,)), p.args[1] if order == 0 else wl.Num("0"))))
                for (head, t), law in self.laws.items():
                    if head == inner.head:
                        out.append(wl.Call(p.head, (wl.Call(about.head, (self.read(law),)), wl.Num("0"))))
                continue
            # A little movement never breaks Det[A[t]] != 0, so it does not limit the slopes.
            short = short or h not in ("Unequal", "Greater", "Less") and (slopes or bool(self.laws))
            out.append(self.read(p))
        for name, (head, args, order) in self.named.items():
            out.append(wl.Call(wl.Sym("Element"), (name, self.declared[head])))
        return out, short


def _in_motion(definitions: Sequence[str], assumptions: Sequence[str], steps: Sequence[Dict[str, Any]], deadline: float) -> Dict[int, Dict[str, Any]]:
    """The answers for the steps about matrices that are functions, as rho[t]. The others are left to the ordinary check."""
    if not any(re.search(r"Matrices\[", code) for code in assumptions):
        return {}
    given: List[Any] = []
    lost = False
    try:
        rules = [r for r in (wl.parse_rule_ast(c) for c in definitions) if r is not None and not wl.says_nothing(r)]
        if any(r.index for r in rules) or wl.rules_are_circular(rules):
            return {}
    except wl.WLParseError:
        return {}
    for code in assumptions:
        try:
            given.extend(_and_parts(wl.substitute_ast(wl.parse_wl(code), rules)))
        except wl.WLParseError:
            lost = True
    declared: Dict[Any, Any] = {}
    for p in given:
        if _head_name(p) == "Element" and len(p.args) == 2 and _head_name(p.args[1]) == "Matrices":
            for name in p.args[0].args if _head_name(p.args[0]) == "Alternatives" else (p.args[0],):
                if isinstance(name, wl.Call) and _head_name(name) != "Subscript" and _head_name(name) not in wl.BUILTIN_FUNCS:
                    declared[name.head] = p.args[1]
    out: Dict[int, Dict[str, Any]] = {}
    for index, st in enumerate(steps):
        if st.get("tolerance") is not None or time.monotonic() > deadline or not (st.get("left") and st.get("right")):
            continue
        try:
            raw = [wl.parse_wl(st[k]) for k in ("left", "right")]
            told = [p for e in st.get("equations") or [] for p in _and_parts(wl.substitute_ast(wl.parse_wl(e), rules))]
            motion = _Motion(declared, given + told)
            sides = [wl.substitute_ast(a, rules) for a in raw]
            if not any(motion.mentions(a) or any(_head_name(n) == "D" and motion.of_matrices(n) for n in _ast_walk(a)) for a in sides):
                continue
            left, right = [motion.read(a) for a in sides]
            facts, short = motion.facts()
        except (_NoMotion, wl.WLParseError):
            continue
        share = time.monotonic() + max(0.5, (deadline - time.monotonic()) / (len(steps) - index))
        answer = _run_single_pass([], facts, [{"left": left, "right": right}], share)[0]
        if answer["tag"] == "SAME_TEXT":
            answer["tag"] = "VERIFIED" if sides[0] != sides[1] else "BY_DEFINITION" if raw[0] != raw[1] else "SAME_TEXT"
        if answer["tag"] in _FAILING and (short or lost):
            answer = {k: v for k, v in answer.items() if k not in ("at", "leftValue", "rightValue", "relation", "factor", "factorTeX")}
            answer["tag"] = "INCONCLUSIVE"
        if answer.get("at"):
            probe = wl.WLContext()
            for name, (head, args, order) in motion.named.items():
                as_shown = probe.format_display(probe.to_sympy(head)) + "'" * order + "(" + ", ".join(probe.format_display(probe.to_sympy(a)) for a in args) + ")"
                plain = _ident_display_name(probe.get_subscript_symbol(name).name if isinstance(name, wl.Call) else name.name)
                answer["at"] = re.sub(r"(^|, )" + re.escape(plain) + " = ", lambda m, new=as_shown: m.group(1) + new + " = ", answer["at"])
        out[index] = answer
    return out


# === Averages ===

_AVERAGE_HEADS: Set[str] = {"Expectation", "Variance", "StandardDeviation", "Covariance", "Probability"}
_SAID_HEADS: Set[str] = {"Independent", "RandomQuantity", "Distributed"}


class _NoAverage(Exception):
    """An average can't be worked out here. The message, if any, says why."""


def _call(name: str, *args: Any) -> Any:
    return wl.Call(wl.Sym(name), tuple(args))


def _swapped(node: Any, table: Dict[Any, Any]) -> Any:
    """An AST with whole parts replaced, the outermost first."""
    if node in table:
        return table[node]
    if isinstance(node, wl.Call):
        return wl.Call(_swapped(node.head, table), tuple(_swapped(a, table) for a in node.args))
    return wl.Lst(tuple(_swapped(a, table) for a in node.items)) if isinstance(node, wl.Lst) else node


def _is_name(node: Any) -> bool:
    return isinstance(node, wl.Sym) and node.name not in wl.BUILTIN_FUNCS and node.name not in wl.DOMAIN_NAMES or _head_name(node) in ("Subscript", "OverHat", "OverBar", "OverTilde", "Superscript")


def _names_in(node: Any) -> Set[Any]:
    """The quantities in an AST, a name with an index as a whole, and no heads of functions."""
    if _is_name(node):
        return {node}
    if isinstance(node, wl.Call):
        return {n for a in node.args for n in _names_in(a)} | (_names_in(node.head) if isinstance(node.head, wl.Call) and _head_name(node.head) != "Subscript" else set())
    return {n for a in node.items for n in _names_in(a)} if isinstance(node, wl.Lst) else set()


def _is_unnamed_call(node: Any) -> bool:
    """f[x], where f is known only by name."""
    if not isinstance(node, wl.Call) or _is_name(node):
        return False
    if isinstance(node.head, wl.Call):
        return _head_name(node.head) == "Subscript"
    # \[Pi][w] is a density that the paper calls pi.
    return node.head.name == "Pi" or node.head.name not in wl.BUILTIN_FUNCS | _AVERAGE_HEADS | _SAID_HEADS | _FIELD_HEADS | {"Alternatives", "Boole", "Conditioned", "ForAll"} if isinstance(node.head, wl.Sym) else False


def _same_calls(calls: Iterable[Any]) -> Tuple[Dict[Any, Any], bool]:
    """One form for the calls of a function with equal arguments, as f[(x + 1)^2] and f[x^2 + 2 x + 1], and whether any others may be equal."""
    groups: Dict[Any, List[Any]] = {}
    for n in dict.fromkeys(calls):
        groups.setdefault((n.head, len(n.args)) if isinstance(n, wl.Call) else n, []).append(n)
    table: Dict[Any, Any] = {}
    sure = True
    for (_, group) in groups.items():
        if len(group) < 2 or _head_name(group[0]) == "D":
            continue
        names = sorted({x for n in group for a in n.args for x in _names_in(a)}, key=str)
        values = {x: wl.Num(str(1.1 + ((k * 0.6180339887) % 1))) for k, x in enumerate(names)}
        seen: List[Tuple[List[complex], Any]] = []
        for n in group:
            if all(_is_name(a) or isinstance(a, wl.Str) or _head_name(a) in ("Alternatives", "Conditioned") for a in n.args):
                continue
            try:
                at = [complex(wl.WLContext().to_sympy(_swapped(a, values)).evalf()) for a in n.args]
            except Exception:
                sure = False
                continue
            same = next((m for old, m in seen if all(abs(a - b) < 1e-9 * (1 + abs(a)) for a, b in zip(at, old))), None)
            if same is not None:
                table[n] = same
            else:
                seen.append((at, n))
    return table, sure


def _total(terms: Sequence[Any]) -> Any:
    return wl.Num("0") if not terms else terms[0] if len(terms) == 1 else _call("Plus", *terms)


def _product(factors: Sequence[Any]) -> Any:
    return wl.Num("1") if not factors else factors[0] if len(factors) == 1 else _call("Times", *factors)


_MINUS = wl.Num("-1")
_ONE, _ZERO = wl.Num("1"), wl.Num("0")


class _Averages:
    """Averages over what is said to be random. By linearity, and by independence exactly as it is stated, both sides are brought to
    averages that can't be taken further, and each of those counts as one more unknown: what holds then is proved. What doesn't is tried
    with a handful of outcomes, in place of every random quantity, that have fixed probabilities.

    With RandomQuantity[x, q[x]] an average is an integral over the density q, and integrals over x are treated alike."""

    LINEAR = {"Dot", "KroneckerProduct", "Tr", "Transpose", "ConjugateTranspose", "Conjugate", "Times", "Plus"}

    def __init__(self, asts: Sequence[Any], given: Sequence[Any]):
        self.asts = [self.plain(a) for a in asts]
        self.given = [self.plain(p) for p in given]
        self.shapes: Dict[Any, Tuple[Any, Any]] = {}
        self.sets: Dict[Any, Any] = {}
        for p in self.given:
            if _head_name(p) == "Element" and len(p.args) == 2 and _head_name(p.args[1]) in ("Matrices", "Vectors") and p.args[1].args:
                size = p.args[1].args[0]
                shape = tuple(size.items) if isinstance(size, wl.Lst) else (size, _ONE)
                if len(shape) != 2:
                    raise _NoAverage()
                for n in p.args[0].args if _head_name(p.args[0]) == "Alternatives" else (p.args[0],):
                    self.shapes[n], self.sets[n] = shape, p.args[1]
        # A matrix has the size of its mean, though not its field.
        for p in self.given:
            if _head_name(p) == "Equal" and len(p.args) == 2:
                for a, b in (p.args, p.args[::-1]):
                    if _head_name(a) == "Expectation" and _is_name(a.args[0]) and _is_name(b):
                        for one, other in ((a.args[0], b), (b, a.args[0])):
                            if one in self.shapes and other not in self.shapes:
                                self.shapes[other] = self.shapes[one]
                                self.sets[other] = wl.Call(self.sets[one].head, (self.sets[one].args[0], wl.Sym("Complexes")))
        self.find_random()
        self.means: Dict[Any, Any] = {}
        self.mean_facts: List[Any] = []
        self.apart: List[List[Set[Any]]] = self.entries
        self.probe = wl.WLContext()
        self.atoms: Dict[Any, Any] = {}

    def plain(self, node: Any) -> Any:
        """Variances, covariances and probabilities as averages."""
        if isinstance(node, wl.Lst):
            return wl.Lst(tuple(self.plain(a) for a in node.items))
        if not isinstance(node, wl.Call):
            return node
        h = _head_name(node)
        args = tuple(self.plain(a) for a in node.args)
        if h in _AVERAGE_HEADS and any("Distribution" in _head_name(a) for a in args) or h == "Distributed" or h == "Expectation" and len(args) != 1:
            raise _NoAverage("Averages over a named distribution can only be checked with Wolfram, not with SymPy.")

        def off(x: Any) -> Any:
            return _call("Plus", x, _call("Times", _MINUS, _call("Expectation", x)))

        if h in _AVERAGE_HEADS and h != "Probability" and any(_head_name(a) == "Conditioned" for a in args):
            # Given an event, an average is taken over the outcomes in it. Given another random quantity it is itself random, which the
            # rules here know nothing of: see examples.outcomes.
            a, b = args[0].args if _head_name(args[0]) == "Conditioned" else (None, None)
            if h != "Expectation" or _head_name(b) not in ("Equal", "Unequal", "Less", "LessEqual", "Greater", "GreaterEqual", "And", "Or", "Not", "Element"):
                raise _NoAverage()
            return _call("Divide", _call("Expectation", _call("Times", a, _call("Boole", b))), _call("Expectation", _call("Boole", b)))
        if h == "Variance" and len(args) == 1:
            return _call("Expectation", _call("Power", off(args[0]), wl.Num("2")))
        if h == "StandardDeviation" and len(args) == 1:
            return _call("Sqrt", _call("Expectation", _call("Power", off(args[0]), wl.Num("2"))))
        if h == "Covariance" and len(args) == 2:
            return _call("Expectation", _call("Times", off(args[0]), off(args[1])))
        if h == "Probability" and len(args) == 1:
            if _head_name(args[0]) == "Conditioned" and len(args[0].args) == 2:
                a, b = args[0].args
                return _call("Divide", _call("Expectation", _call("Boole", _call("And", a, b))), _call("Expectation", _call("Boole", b)))
            return _call("Expectation", _call("Boole", args[0]))
        if h in _AVERAGE_HEADS and h != "Expectation":
            raise _NoAverage()
        return wl.Call(self.plain(node.head) if isinstance(node.head, wl.Call) else node.head, args)

    # What is random.

    def find_random(self) -> None:
        self.density: Optional[Tuple[Any, Any]] = None
        said: List[Any] = []
        groups: List[List[Any]] = []
        for p in self.given:
            for n in _ast_walk(p):
                if _head_name(n) == "RandomQuantity" and len(n.args) == 2 and _is_name(n.args[0]) and not _is_name(n.args[1]) and n.args[0] in _names_in(n.args[1]):
                    if self.density is not None and self.density != n.args:
                        raise _NoAverage()
                    self.density = n.args
                    said.append(n.args[0])
                elif _head_name(n) in ("RandomQuantity", "Independent"):
                    flat = [list(a.items) if isinstance(a, wl.Lst) else [a] for a in n.args]
                    said.extend(x for g in flat for x in g)
                    if _head_name(n) == "Independent":
                        groups.append(flat)
        bodies = [n.args[0] for a in self.asts for n in _ast_walk(a) if _head_name(n) == "Expectation"]
        bodies_said = [n.args[0] for a in self.given for n in _ast_walk(a) if _head_name(n) == "Expectation"]
        # Random is what is said to be so, and what an average is taken of when it stands there alone. Everything else is fixed.
        self.random: Set[Any] = {x for x in said if _is_name(x)} | {b for b in bodies + bodies_said if _is_name(b)}
        sizes = {n for s in self.shapes.values() for d in s for n in _names_in(d)}
        for x in said:
            if not _is_name(x) and not self.moves(x):
                self.random |= _names_in(x) - sizes
        for b in bodies:
            if not self.moves(b):
                names = _names_in(b) - sizes
                if len(names) != 1:
                    raise _NoAverage("NOTHING_RANDOM")
                self.random |= names
        # What a fact says is worked out from random quantities is random too.
        for _ in range(4):
            for p in self.given:
                if _head_name(p) == "Equal" and not _ast_has_head(p, {"Expectation"}) and any(self.moves(a) for a in p.args):
                    self.random |= {a for a in p.args if _is_name(a)}
        # x_i under a sum over i stands for many quantities.
        for a in self.asts + self.given:
            if _head_name(a) != "ForAll" and wl._bound_in(a) & {letter for x in self.random if not isinstance(x, wl.Sym) for letter in wl._letters(x)}:
                raise _NoAverage()
        self.entries: List[List[Set[Any]]] = []
        for flat in groups:
            entry = [s for s in ({n for x in g for n in _names_in(x) & self.random} for g in flat) if s]
            if len(entry) > 1 and sum(map(len, entry)) == len(set().union(*entry)):
                self.entries.append(entry)
        if self.density is not None and len({x for a in self.asts for x in self.moving(a)} - {self.density[0]}) > 0:
            raise _NoAverage()

    def moving(self, node: Any) -> Set[Any]:
        return _names_in(node) & self.random

    def moves(self, node: Any) -> bool:
        return bool(self.moving(node))

    def shape(self, node: Any) -> Optional[Tuple[Any, Any]]:
        """Rows and columns, or None for a number."""
        if node in self.shapes:
            return self.shapes[node]
        h = _head_name(node)
        if not h or _is_name(node):
            return None
        args = node.args
        if h in ("Transpose", "ConjugateTranspose", "PseudoInverse") and args:
            s = self.shape(args[0])
            return None if s is None else (s[1], s[0])
        if h in ("Expectation", "Inverse", "MatrixExp", "MatrixLog", "MatrixPower", "Conjugate", "Divide", "Re", "Im", "D") and args:
            return self.shape(args[0])
        if h == "IdentityMatrix":
            return (args[0], args[0])
        if h in ("Plus", "Times"):
            return next((s for s in map(self.shape, args) if s is not None), None)
        if h == "Dot":
            parts = [self.shape(a) for a in args]
            if None in parts:
                raise _NoAverage()
            first = (_ONE, parts[0][0]) if parts[0][1] == _ONE and parts[0][0] != _ONE and len(parts) > 1 and parts[1][0] == parts[0][0] else parts[0]
            if first[0] == _ONE and parts[-1][1] == _ONE:
                return None
            return (parts[-1][1], _ONE) if first[0] == _ONE else (first[0], parts[-1][1])
        if h == "KroneckerProduct" and len(args) == 2:
            a, b = self.shape(args[0]), self.shape(args[1])
            if a is None or b is None:
                raise _NoAverage()
            return (_call("Times", a[0], b[0]), _call("Times", a[1], b[1]))
        return None

    # Sums of products.

    def terms(self, node: Any) -> List[Tuple[Tuple[Any, ...], Any]]:
        """A sum of terms, each some numbers and at most one matrix."""
        h = _head_name(node)
        matrix = self.shape(node) is not None
        alone = [((), node)] if matrix else [((node,), None)]
        if not self.moves(node) or _is_name(node):
            return alone

        def crossed(lists: Sequence[Any], build: Any) -> List[Tuple[Tuple[Any, ...], Any]]:
            if math.prod(map(len, lists)) > 300:
                raise _NoAverage()
            out = []
            for choice in itertools.product(*lists):
                parts = [m for _, m in choice if m is not None]
                out.append((tuple(f for fs, _ in choice for f in fs), build(parts)))
            return out

        def at_most_one(parts: List[Any]) -> Any:
            if len(parts) > 1:
                raise _NoAverage()
            return parts[0] if parts else None

        args = node.args if isinstance(node, wl.Call) else ()
        if h == "Plus":
            return [t for a in args for t in self.terms(a)]
        if h == "Times":
            return crossed([self.terms(a) for a in args], at_most_one)
        if h == "Divide":
            return [(fs + (_call("Power", args[1], _MINUS),), m) for fs, m in self.terms(args[0])]
        if h == "Power" and not matrix and isinstance(args[1], wl.Num) and args[1].raw in ("2", "3", "4", "5", "6"):
            return crossed([self.terms(args[0])] * int(args[1].raw), at_most_one)
        exponent = args[0] if h == "Exp" else args[1] if h == "Power" and args[0] == wl.Sym("E") else None
        if exponent is not None and _head_name(exponent) == "Plus":
            return [(tuple(_call("Exp", a) for a in exponent.args), None)]
        if h == "Log" and len(args) == 1:
            parts = self.log_parts(args[0])
            if parts is not None:
                return [((f,) if sign > 0 else (_MINUS, f), None) for sign, f in parts]
        if h == "MatrixPower" and isinstance(args[1], wl.Num) and args[1].raw in ("2", "3", "4", "5", "6"):
            return self.terms(_call("Dot", *[args[0]] * int(args[1].raw)))
        if h == "Dot":
            def joined(parts: List[Any]) -> Any:
                flat = [f for p in parts for f in (p.args if _head_name(p) == "Dot" else (p,))]
                return flat[0] if len(flat) == 1 else _call("Dot", *flat)
            out = crossed([self.terms(a) for a in args], joined)
            return out if matrix else [(fs + (m,), None) for fs, m in out]
        if h == "KroneckerProduct":
            return crossed([self.terms(a) for a in args], lambda parts: _call("KroneckerProduct", *parts))
        if h == "Tr":
            return [(fs + (_call("Tr", m),), None) for fs, m in self.terms(args[0])]
        if h == "Transpose":
            return [(fs, _call(h, m)) for fs, m in self.terms(args[0])]
        if h in ("ConjugateTranspose", "Conjugate"):
            return [(tuple(_call("Conjugate", f) for f in fs), None if m is None else _call(h, m)) for fs, m in self.terms(args[0])]
        return alone

    def log_parts(self, node: Any) -> Optional[List[Tuple[int, Any]]]:
        """Log of a product of positive quantities as a sum of logarithms."""
        out: List[Tuple[int, Any]] = []

        def walk(n: Any, sign: int) -> bool:
            h = _head_name(n)
            if h == "Times":
                return all(walk(a, sign) for a in n.args)
            if h == "Divide":
                return walk(n.args[0], sign) and walk(n.args[1], -sign)
            if h == "Power" and isinstance(n.args[1], wl.Num) and n.args[1].raw == "-1":
                return walk(n.args[0], -sign)
            if n in self.positive or isinstance(n, wl.Num) and not n.raw.startswith("-") and float(n.raw) > 0:
                out.append((sign, _call("Log", n)))
                return True
            return False

        return out if walk(node, 1) and len(out) > 1 else None

    # Averages that go no further.

    def separate(self, one: Any, others: Set[Any]) -> bool:
        """Whether one random quantity is independent of all the others together."""
        for entry in self.apart:
            mine = next((g for g in entry if one in g), None)
            if mine is not None and others <= set().union(*entry) - mine:
                return True
        return not others

    def once(self, node: Any, x: Any) -> int:
        """How often x occurs, counting 2 where the average can't be taken inside."""
        if node == x:
            return 1
        if not isinstance(node, (wl.Call, wl.Lst)) or x not in _names_in(node):
            return 0
        if _head_name(node) not in self.LINEAR:
            return 2
        return sum(self.once(a, x) for a in node.args)

    def key(self, factors: Sequence[Any], matrix: Any) -> Any:
        try:
            if any(_ast_has_head(f, _MAT_HEADS | {"Boole"}) for f in factors):
                raise ValueError
            body = str(sp.expand(self.probe.to_sympy(_product(factors)))) if factors else ""
        except Exception:
            body = " ".join(sorted(map(repr, factors)))
        return body, repr(matrix)

    def mean(self, factors: Sequence[Any], matrix: Any) -> Any:
        key = self.key(factors, matrix)
        if key not in self.means:
            body = _product(factors) if matrix is None else _product([*factors, matrix])
            name = wl.Sym(f"avg{len(self.means) + 1}q")
            self.means[key] = name
            shape = self.shape(matrix) if matrix is not None else None
            if shape is not None:
                self.shapes[name] = shape
                kind = self.sets.get(matrix)
                self.sets[name] = kind or _call("Matrices", wl.Lst(shape), wl.Sym("Complexes"))
                self.mean_facts.append(_call("Element", name, self.sets[name]))
            elif self.is_real(body):
                self.mean_facts.append(_call("Element", name, wl.Sym("Reals")))
        return self.means[key]

    def is_real(self, node: Any) -> bool:
        reals = {n for p in self.given if _head_name(p) == "Element" and p.args[1] == wl.Sym("Reals")
                 for n in (p.args[0].args if _head_name(p.args[0]) == "Alternatives" else (p.args[0],))}
        reals |= {p.args[0] for p in self.given if _head_name(p) in ("Greater", "GreaterEqual", "Less", "LessEqual") and len(p.args) == 2 and _is_name(p.args[0])}
        if node in reals or node in self.mean_reals() or isinstance(node, wl.Num) or _head_name(node) in ("Abs", "Boole"):
            return True
        return _head_name(node) in ("Plus", "Times", "Exp") and all(self.is_real(a) for a in node.args) \
            or _head_name(node) == "Power" and self.is_real(node.args[0]) and isinstance(node.args[1], wl.Num) and node.args[1].raw.lstrip("-").isdigit()

    def mean_reals(self) -> Set[Any]:
        return {f.args[0] for f in self.mean_facts if f.args[1] == wl.Sym("Reals")}

    def average(self, body: Any) -> Any:
        return _total([self.term_mean(list(fs), m) for fs, m in self.terms(body)])

    def term_mean(self, factors: List[Any], matrix: Any) -> Any:
        parts = factors + ([matrix] if matrix is not None else [])
        at = len(factors) if matrix is not None else -1
        every = set().union(*(self.moving(p) for p in parts)) if parts else set()
        # A quantity that the term is linear in, and that is independent of the rest, is replaced by its mean.
        for x in sorted(every, key=str):
            if sum(self.once(p, x) for p in parts) == 1 and self.separate(x, every - {x}):
                stands = self.mean([], x) if x in self.shapes else self.mean([x], None)
                parts = [_swapped(p, {x: stands}) for p in parts]
        fixed = [i for i, p in enumerate(parts) if not self.moves(p)]
        rest = [i for i, p in enumerate(parts) if self.moves(p)]
        left = set().union(*(self.moving(parts[i]) for i in rest)) if rest else set()
        # Independent two by two isn't independent all together, so one entry has to cover everything in the term.
        best = [rest] if rest else []
        for entry in self.apart:
            if not left <= set().union(*entry):
                continue
            pieces: List[Tuple[Set[int], List[int]]] = []
            for i in rest:
                mine = {g for g, group in enumerate(entry) if group & self.moving(parts[i])}
                joined = [p for p in pieces if p[0] & mine]
                pieces = [p for p in pieces if not p[0] & mine] + [(mine.union(*(p[0] for p in joined)), [*(j for p in joined for j in p[1]), i])]
            if len(pieces) > len(best):
                best = [sorted(p[1]) for p in pieces]
        out = [parts[i] for i in fixed]
        for piece in best:
            out.append(self.mean([parts[i] for i in piece if i != at], parts[at] if at in piece else None))
        return _product(out)

    def settled(self, node: Any) -> Any:
        """A side with its averages taken as far as they go."""
        if isinstance(node, wl.Lst):
            return wl.Lst(tuple(self.settled(a) for a in node.items))
        if not isinstance(node, wl.Call) or _is_name(node):
            return node
        if self.density is not None and self.over_all(node):
            return self.average(self.settled(node.args[0]))
        if _head_name(node) == "D" and _ast_has_head(node, {"Expectation"}) or _head_name(node) in _BOUND_HEADS and any(_ast_has_head(a, {"Expectation"}) for a in node.args):
            raise _NoAverage()
        args = tuple(self.settled(a) for a in node.args)
        if _head_name(node) == "Expectation":
            return self.average(args[0])
        return wl.Call(node.head, args)

    def rules(self) -> Tuple[Dict[Any, Any], List[Any], bool]:
        """What the facts say averages are, the facts that say something else of them, and whether two of them clash."""
        out: Dict[Any, Any] = {}
        more: List[Any] = []
        clash = False
        names = lambda: set(self.means.values())
        for p in self.given:
            if not self.speaks(p):
                continue
            if _head_name(p) != "Equal" or len(p.args) != 2:
                continue
            a, b = [self.settled(x) for x in p.args]
            for u, w in ((a, b), (b, a)):
                inside = list(u.args) if _head_name(u) == "Plus" else [u]
                lead = next((t for t in inside if t in names() and not any(n == t for o in inside if o is not t for n in _ast_walk(o)) and t not in _names_in(w)), None)
                if lead is None:
                    continue
                value = _total([w] + [_call("Times", _MINUS, t) for t in inside if t is not lead])
                if lead in out:
                    clash = clash or out[lead] != value
                    more.append(_call("Equal", out[lead], value))
                else:
                    out[lead] = value
                break
            else:
                if a != b:
                    more.append(_call("Equal", a, b))
        return out, more, clash

    def speaks(self, p: Any) -> bool:
        return _ast_has_head(p, {"Expectation"}) or self.density is not None and any(self.over_all(n) for n in _ast_walk(p))

    def fixed_facts(self) -> List[Any]:
        return [p for p in self.given if not self.speaks(p) and not _ast_has_head(p, _SAID_HEADS) and not self.moves(p) and _head_name(p) != "ForAll"]

    def proved(self, left: Any, right: Any, deadline: float) -> Optional[Dict[str, Any]]:
        try:
            sides = [self.settled(left), self.settled(right)]
            given, more, clash = self.rules()
        except wl.WLParseError:
            return None
        for _ in range(6):
            sides = [_swapped(s, given) for s in sides]
        more = [_swapped(p, given) for p in more]
        sides, facts = self.renamed(sides, self.fixed_facts() + self.mean_facts + ([] if clash else more))
        if any(self.moves(s) for s in sides):
            return None
        answer = _run_single_pass([], facts, [{"left": sides[0], "right": sides[1]}], deadline)[0]
        if answer["tag"] == "SAME_TEXT":
            answer["tag"] = "VERIFIED"
        if answer["tag"] not in ("VERIFIED", "NUMERIC_OK"):
            return None
        return {**answer, "tag": "UNSURE_ASSUMPTIONS"} if clash else answer

    def renamed(self, asts: Sequence[Any], facts: Sequence[Any]) -> Tuple[List[Any], List[Any]]:
        """Values of functions known only by name, as p[a], each as one more unknown."""
        table: Dict[Any, Any] = {}
        same, self.sure_calls = _same_calls(n for a in list(asts) + list(facts) if _head_name(a) != "ForAll" for n in _ast_walk(a) if _is_unnamed_call(n))
        asts, facts = [_swapped(a, same) for a in asts], [_swapped(f, same) for f in facts]
        if any(_head_name(f) == "Equal" for f in facts) and any(len({m for m in _ast_walk(wl.Lst(tuple(asts))) if _is_unnamed_call(m) and m.head == n.head}) > 1
                                                                for a in asts for n in _ast_walk(a) if _is_unnamed_call(n) and not all(map(_is_name, n.args))):
            self.sure_calls = False
        for a in list(asts) + list(facts):
            for n in _ast_walk(a):
                if (_is_unnamed_call(n) or _head_name(n) == "D" and _is_unnamed_call(n.args[0])) and n not in table:
                    table[n] = wl.Sym(f"val{len(table) + 1}q")
        self.values = table
        return [_swapped(a, table) for a in asts], [_swapped(f, table) for f in facts if _head_name(f) != "ForAll"]

    def unused(self, sides: Sequence[Any]) -> List[Any]:
        """Facts about functions that a few values can't keep to: what holds for all x, or at a point that the step does not have."""
        calls = [n for a in sides for n in _ast_walk(a) if _is_unnamed_call(n)]
        heads, names = {n.head for n in calls}, {x for a in sides for x in _names_in(a)} | self.random
        return [p for p in self.given if not _ast_has_head(p, _SAID_HEADS) and (_head_name(p) == "ForAll" or any(
            _is_unnamed_call(n) and n.head in heads and n not in calls and not _names_in(n) <= names for n in _ast_walk(p)))]

    # A few outcomes.

    def model(self) -> Tuple[Dict[Any, int], int, bool, int]:
        """Which list of outcomes each random quantity is drawn from (0: one that all the others may bear on), how many lists, whether
        they show all the independence that is stated, and how many outcomes each has."""
        used = {x for a in self.asts for x in self.moving(a)} | {x for p in self.given if self.speaks(p) for x in self.moving(p)}
        entries = [e for e in ([g & used for g in entry if g & used] for entry in self.entries) if len(e) > 1]

        def covers(one: Any, other: Any) -> bool:
            return set().union(*other) <= set().union(*one) and all(sum(bool(g & group) for g in other) <= 1 for group in one)

        place: Dict[Any, int] = {}
        whole = True
        if entries:
            main = next((e for e in entries if all(covers(e, o) for o in entries)), None)
            whole = main is not None
            if main is not None:
                place = {x: i + 1 for i, group in enumerate(main) for x in group}
            else:
                for x in sorted(set().union(*(g for e in entries for g in e)), key=str):
                    taken = {place.get(y) for e in entries if any(x in g for g in e) for g in e if x not in g for y in g}
                    place[x] = next(i for i in range(1, 20) if i not in taken)
        count = max([1, *place.values()])
        if count > 4:
            raise _NoAverage()
        return {x: place.get(x, 0 if entries else 1) for x in used}, count, whole, 3 if count <= 2 else 2

    def outcomes(self) -> Tuple[List[Tuple[Any, Dict[Any, Any]]], bool]:
        place, count, whole, kinds = self.model()
        numbers = {2: (1, 2), 3: (1, 2, 3)}[kinds]
        out = []
        self.shown: Dict[str, str] = {}
        for n, choice in enumerate(itertools.product(range(kinds), repeat=count)):
            weight = sp.prod([sp.Rational(numbers[(k + i) % kinds], sum(numbers)) for i, k in enumerate(choice)])
            values = {}
            for x, at in place.items():
                k = choice[at - 1] if at else n
                name = f"o{sorted(place, key=str).index(x)}c{k + 1}q"
                self.shown[name] = f"{self.written(x)} in case {k + 1}"
                values[x] = wl.Sym(name)
            out.append((_call("Divide", wl.Num(str(weight.p)), wl.Num(str(weight.q))), values))
        return out, whole

    def written(self, node: Any) -> str:
        h, args = _head_name(node), getattr(node, "args", ())
        if isinstance(node, wl.Sym):
            return node.display or _ident_display_name(node.name)
        if isinstance(node, wl.Num):
            return node.raw
        if isinstance(node, wl.Str):
            return node.value
        if h == "Subscript":
            return self.written(args[0]) + "_" + ",".join(map(self.written, args[1:]))
        if h in ("OverHat", "OverBar", "OverTilde") and args:
            return self.written(args[0]) + h[4:].lower()
        if h == "Alternatives":
            return " | ".join(map(self.written, args))
        if h == "D" and len(args) == 2:
            return f"d{self.written(args[0])}/d{self.written(args[1])}"
        if _is_unnamed_call(node):
            return f"{self.written(node.head)}({', '.join(map(self.written, args))})"
        try:
            return self.probe.format_display(self.probe.to_sympy(node))
        except Exception:
            return "a value"

    def spread(self, node: Any, cases: Sequence[Tuple[Any, Dict[Any, Any]]]) -> Any:
        """An AST with each average as a sum over the outcomes."""
        if isinstance(node, wl.Lst):
            return wl.Lst(tuple(self.spread(a, cases) for a in node.items))
        if not isinstance(node, wl.Call) or _is_name(node):
            return node
        args = tuple(self.spread(a, cases) for a in node.args)
        if _head_name(node) == "Expectation":
            return _total([_call("Times", w, _swapped(args[0], values)) for w, values in cases])
        if _head_name(node) == "Boole":
            return _call("Piecewise", wl.Lst((wl.Lst((_ONE, args[0])),)), _ZERO)
        if _head_name(node) == "D" and _ast_has_head(node, {"Expectation"}):
            raise _NoAverage()
        return wl.Call(node.head, args)

    def tried(self, sides: Sequence[Any], deadline: float) -> Dict[str, Any]:
        """The step with a few outcomes. The sides may be one claim."""
        cases, whole = self.outcomes()
        table: Dict[Any, Any] = {}
        facts: List[Any] = []
        lost = self.unused(sides)
        apart = {x: s for _, values in cases for x, s in values.items()}
        limited = {n for p in self.given if _head_name(p) != "Element" and not self.speaks(p) and not _ast_has_head(p, _SAID_HEADS) for n in _names_in(p)}
        for p in self.given:
            if _ast_has_head(p, _SAID_HEADS):
                continue
            if self.speaks(p):
                if any(n == wl.Sym("Infinity") for n in _ast_walk(p)):
                    continue  # A few outcomes have every mean.
                if any(_is_unnamed_call(n) and any(a in self.shapes or self.shape(a) is not None for a in n.args) for n in _ast_walk(p)):
                    lost.append(p)
                    continue
                if _head_name(p) == "Equal" and len(p.args) == 2:
                    done = False
                    for a, b in (p.args, p.args[::-1]):
                        x = a.args[0] if _head_name(a) == "Expectation" else None
                        if x is None or x not in apart or self.moves(b) or _ast_has_head(b, {"Expectation"}) or x in table:
                            continue
                        if _is_name(b) and b not in table and b not in limited:
                            table[b] = self.spread(a, cases)  # The mean is what the outcomes make it.
                            done = True
                        elif x not in limited or not self.nonlinear(x):
                            # The last outcome makes up for the others.
                            last = cases[-1][1][x]
                            weight = [w for w, values in cases if values[x] == last]
                            rest = [_call("Times", _MINUS, w, values[x]) for w, values in cases if values[x] != last]
                            table[last] = _call("Times", _call("Divide", _ONE, _total(weight)), _total([b] + rest))
                            table[x] = last
                            done = True
                        if done:
                            break
                    if done:
                        continue
                facts.append(self.spread(p, cases))
            elif self.moves(p):
                seen = []
                for _, values in cases:
                    one = _swapped(p, values)
                    if one not in seen:
                        seen.append(one)
                facts.extend(seen)
            elif _head_name(p) != "ForAll":
                facts.append(p)
        for n, s in self.sets.items():
            if n in apart:
                facts.extend(_call("Element", values[n], s) for _, values in cases)
            elif n not in self.means.values():
                facts.append(_call("Element", n, s))
        facts = list(dict.fromkeys(facts))
        for x in list(table):
            if x in apart:
                del table[x]
        asts = [self.spread(s, cases) for s in sides]
        for _ in range(4):
            asts, facts = [_swapped(a, table) for a in asts], [_swapped(f, table) if _head_name(f) != "Element" or f.args[0] not in table else wl.Sym("True") for f in facts]
        asts, facts = self.renamed(asts, facts)
        return self.judged(asts, facts, lost, whole, deadline)

    def nonlinear(self, x: Any) -> bool:
        """Whether something is said of x that moving its values would break."""
        return any(x in _names_in(p) and _head_name(p) not in ("Element", "HermitianMatrixQ", "SymmetricMatrixQ") and not self.speaks(p)
                   and not _ast_has_head(p, _SAID_HEADS) for p in self.given)

    def judged(self, asts: Sequence[Any], facts: Sequence[Any], lost: Sequence[Any], whole: bool, deadline: float) -> Dict[str, Any]:
        step = {"claim": asts[0]} if len(asts) == 1 else {"left": asts[0], "right": asts[1]}
        answer = _run_single_pass([], [f for f in facts if f != wl.Sym("True")], [step], deadline)[0]
        tag = answer["tag"]
        if tag in ("VERIFIED", "NUMERIC_OK", "SAME_TEXT", "BY_ASSUMPTION"):
            self.possible = True
            if not whole:
                return {**answer, "tag": "INCONCLUSIVE"}
            return {**answer, "tag": "NUMERIC_OK", "points": answer.get("points") or 1, "domainKind": "averages"}
        if tag in _FAILING or tag == "UNREAD_ASSUMPTIONS":
            self.possible = tag != "UNREAD_ASSUMPTIONS"
            if not self.sure_calls:
                return {**_blank_answer(), "tag": "INCONCLUSIVE"}
            kept = {k: v for k, v in answer.items() if k not in ("condition", "conditionTeX", "conditionProved")}
            if lost or tag == "UNREAD_ASSUMPTIONS":
                said = [self.tex(p) for p in lost]
                kept = {k: v for k, v in kept.items() if k not in ("at", "leftValue", "rightValue", "relation", "factor", "factorTeX")}
                return {**kept, "tag": "UNREAD_ASSUMPTIONS", "unreadTeX": [s for s in said if s][:2] or [s for s in answer.get("unreadTeX", []) if not re.search(r"\bo\d+c|val\d", s)]}
            at = kept.get("at", "")
            # Weights are shown as the probabilities that they stand for.
            for names in self.scaled:
                drawn = {n: re.search(rf"\b{n} = ([-+.\de]+)", at) for n in names}
                if all(drawn.values()):
                    total = sum(float(m.group(1)) for m in drawn.values())
                    for n, m in drawn.items():
                        at = at.replace(m.group(0), f"{n} = {float(m.group(1)) / total:.6g}")
            back = {**{s.name: self.written(n) for n, s in self.values.items()}, **self.shown}
            for name, text in back.items():
                at = re.sub(rf"\b{name}\b", lambda m, new=text: new, at)
            return {**kept, "tag": "COUNTEREXAMPLE", "at": at}
        return {**answer, "tag": tag if tag in ("CONTRADICTORY", "SHAPES", "UNDEFINED") else "INCONCLUSIVE"}

    def tex(self, node: Any) -> str:
        if _is_unnamed_call(node) and isinstance(node.head, wl.Call):
            return rf"{self.tex(node.head)}\left({', '.join(map(self.tex, node.args))}\right)"
        try:
            return self.probe.format_latex(self.probe.to_sympy(node, evaluate=False))
        except Exception:
            return ""

    def over_all(self, node: Any) -> bool:
        """Integrate[..., x] or Integrate[..., {x, -Infinity, Infinity}] over the variable of the density."""
        if self.density is None or _head_name(node) != "Integrate" or len(node.args) != 2:
            return False
        x, spec = self.density[0], node.args[1]
        ends = (_call("Times", _MINUS, wl.Sym("Infinity")), wl.Sym("Infinity"))
        return spec == x or isinstance(spec, wl.Lst) and len(spec.items) == 3 and spec.items[0] == x and spec.items[1:] == ends

    positive: Set[Any] = frozenset()  # type: ignore[assignment]
    sure_calls = True
    scaled: Sequence[Sequence[str]] = ()

    def answer(self, sides: Sequence[Any], deadline: float) -> Dict[str, Any]:
        self.possible = False
        self.shown, self.values = {}, {}
        half = time.monotonic() + max(0.5, (deadline - time.monotonic()) / 2)
        found = self.proved(*sides, half) if len(sides) == 2 else None
        if found is not None:
            # A proof from means that can't all be so proves nothing.
            if found["tag"] in ("VERIFIED", "NUMERIC_OK") and any(self.speaks(p) and _head_name(p) == "Equal" for p in self.given):
                tried = self.tried(sides, deadline)
                if tried["tag"] == "CONTRADICTORY":
                    return tried
                if not self.possible and tried["tag"] != "UNREAD_ASSUMPTIONS" or tried["tag"] == "UNREAD_ASSUMPTIONS" and not tried.get("unreadTeX"):
                    return {**found, "tag": "UNSURE_ASSUMPTIONS"}
            return found
        out = self.tried(sides, deadline)
        inside = {x for a in self.asts for x in self.moving(a)}
        if out["tag"] == "COUNTEREXAMPLE" and len(sides) == 2 and len(inside) > 1:
            # Whether it would hold if they were independent.
            self.apart = [[{x} for x in sorted(inside, key=str)]]
            self.means, self.mean_facts = {}, []
            if self.proved(*sides, deadline) is not None:
                return {**out, "tag": "CONDITIONAL", "conditionTeX": r"\text{Independent}\left(" + ",".join(self.tex(x) for x in sorted(inside, key=str)) + r"\right)", "conditionProved": True}
        return out


class _Densities(_Averages):
    """The same for averages that are integrals over a density known only by name."""

    def __init__(self, asts: Sequence[Any], given: Sequence[Any]):
        super().__init__(asts, given)
        self.x, self.q = self.density
        if not _is_unnamed_call(self.q):
            raise _NoAverage()
        self.asts = [self.integral(a) for a in self.asts]
        self.given = [self.integral(p) for p in self.given]
        self.positive = {self.q}
        self.known: Dict[Any, Any] = {}
        self.said_positive: List[Any] = []
        rest = []
        for p in self.given:
            for part in self.opened(p):
                part = self.related(part)
                if _head_name(part) == "Greater" and part.args[1] == _ZERO and _is_unnamed_call(part.args[0]):
                    self.positive.add(part.args[0])
                    continue
                bare = [a for a in part.args if _is_unnamed_call(a) and self.x in _names_in(a)] if _head_name(part) == "Equal" and len(part.args) == 2 else []
                bare = [a for a in bare if a != self.q and not any(n == a for n in _ast_walk(part.args[1] if part.args[0] == a else part.args[0]))]
                if bare:
                    self.known[bare[0]] = part.args[1] if part.args[0] == bare[0] else part.args[0]
                    continue
                rest.append(part)
        self.given = rest
        same, _ = _same_calls(n for a in self.asts + self.given for n in _ast_walk(a) if _is_unnamed_call(n) and self.x in _names_in(n))
        self.asts, self.given = [_swapped(a, same) for a in self.asts], [_swapped(p, same) for p in self.given]
        self.asts = [self.slopes(self.related(a)) for a in self.asts]
        self.given = [p if _ast_has_head(p, _SAID_HEADS) else self.slopes(self.related(p)) for p in self.given]
        # What a logarithm is taken of is a density or another positive function.
        for a in self.asts + self.given:
            for n in _ast_walk(a):
                if _head_name(n) == "Log" and len(n.args) == 1:
                    self.positive |= {f for f in _ast_walk(n.args[0]) if _is_unnamed_call(f)}
        self.slopes_of_one = {n for a in self.asts + self.given for n in _ast_walk(a) if _head_name(n) == "D" and n.args[0] == self.q}

    def opened(self, p: Any) -> List[Any]:
        """What is said for all x, or where the density isn't 0, holds everywhere that counts."""
        if _head_name(p) == "ForAll" and len(p.args) == 2 and p.args[0] == self.x:
            return [q for part in _and_parts(p.args[1]) for q in self.opened(part)]
        if _head_name(p) == "Implies" and p.args[0] == _call("Greater", self.q, _ZERO):
            return [q for part in _and_parts(p.args[1]) for q in self.opened(part)]
        return [p]

    def related(self, node: Any) -> Any:
        for _ in range(6):
            node = _swapped(node, self.known)
        return node

    def integral(self, node: Any) -> Any:
        """Averages as integrals over the density."""
        if isinstance(node, wl.Lst):
            return wl.Lst(tuple(self.integral(a) for a in node.items))
        if not isinstance(node, wl.Call) or _is_name(node):
            return node
        if _head_name(node) == "RandomQuantity":
            return node
        args = tuple(self.integral(a) for a in node.args)
        if _head_name(node) == "Expectation":
            return _call("Integrate", _call("Times", self.density[1], args[0]), self.density[0])
        return wl.Call(node.head, args)

    def moves(self, node: Any) -> bool:
        return self.density[0] in _names_in(node) if self.density is not None else super().moves(node)

    def slopes(self, node: Any) -> Any:
        if isinstance(node, wl.Lst):
            return wl.Lst(tuple(self.slopes(a) for a in node.items))
        if not isinstance(node, wl.Call) or _is_name(node):
            return node
        if _head_name(node) == "D":
            if len(node.args) != 2 or not isinstance(node.args[1], wl.Sym) or node.args[1] == self.density[0]:
                raise _NoAverage()
            return self.slope(self.slopes(node.args[0]), node.args[1])
        return wl.Call(node.head, tuple(self.slopes(a) for a in node.args))

    def slope(self, node: Any, t: Any) -> Any:
        if node == t:
            return _ONE
        if not any(n == t for n in _ast_walk(node)):
            return _ZERO
        if _is_name(node):
            raise _NoAverage()
        if _is_unnamed_call(node):
            return _call("D", node, t)
        h, args = _head_name(node), getattr(node, "args", ())
        if self.over_all(node):
            return wl.Call(node.head, (self.slope(args[0], t), args[1]))
        if h == "Plus":
            return _total([s for s in (self.slope(a, t) for a in args) if s != _ZERO])
        if h == "Times":
            slopes = [(i, self.slope(a, t)) for i, a in enumerate(args)]
            return _total([_product(args[:i] + (s,) + args[i + 1:]) for i, s in slopes if s != _ZERO])
        if h == "Divide":
            up, down = self.slope(args[0], t), self.slope(args[1], t)
            first = _call("Divide", up, args[1])
            return first if down == _ZERO else _call("Plus", first, _call("Times", _MINUS, args[0], down, _call("Power", args[1], wl.Num("-2"))))
        if h == "Log" and len(args) == 1:
            return _call("Divide", self.slope(args[0], t), args[0])
        if h == "Exp":
            return _call("Times", node, self.slope(args[0], t))
        if h == "Power" and not any(n == t for n in _ast_walk(args[1])):
            return _call("Times", args[1], _call("Power", args[0], _call("Plus", args[1], _MINUS)), self.slope(args[0], t))
        raise _NoAverage()

    def term_mean(self, factors: List[Any], matrix: Any) -> Any:
        if matrix is not None:
            raise _NoAverage()
        fixed = [f for f in factors if not self.moves(f)]
        moving = [f for f in factors if self.moves(f)]
        if any(self.over_all(n) for f in moving for n in _ast_walk(f)):
            raise _NoAverage()
        table: Dict[Any, Any] = {}
        for f in moving:
            for n in _ast_walk(f):
                if _is_unnamed_call(n) or _head_name(n) == "D":
                    table.setdefault(n, self.atoms.setdefault(n, wl.Sym(f"fun{len(self.atoms) + 1}q")))
        for n in {self.q, *self.slopes_of_one}:
            self.atoms.setdefault(n, wl.Sym(f"fun{len(self.atoms) + 1}q"))
        table = {n: s for n, s in table.items() if _head_name(n) == "D"} if any(_head_name(n) == "D" for n in table) else table
        table = {**{n: self.atoms[n] for n in self.atoms}, **table}
        body = self.probe.to_sympy(_swapped(_product(moving), table))
        body = sp.powsimp(sp.expand(body))
        number, body = body.as_independent(*body.free_symbols, as_Add=False) if body.free_symbols else (body, sp.Integer(1))
        out = list(fixed)
        if number != 1:
            if not number.is_Rational:
                raise _NoAverage()
            out.append(_call("Divide", wl.Num(str(number.p)), wl.Num(str(number.q))))
        if body == self.probe.to_sympy(self.atoms[self.q]):
            return _product(out)  # The density integrates to 1.
        if any(body == self.probe.to_sympy(self.atoms[d]) for d in self.slopes_of_one):
            return _ZERO
        key = (str(body), "")
        if key not in self.means:
            self.means[key] = wl.Sym(f"avg{len(self.means) + 1}q")
        return _product(out + [self.means[key]])

    def terms(self, node: Any) -> List[Tuple[Tuple[Any, ...], Any]]:
        # Constants inside a logarithm come out of it too.
        return super().terms(node)

    def tried(self, sides: Sequence[Any], deadline: float) -> Dict[str, Any]:
        """The density with a few points, each with a probability of its own."""
        kinds = 3
        facts: List[Any] = []
        funcs = {n for a in list(sides) + self.given for n in _ast_walk(a) if (_is_unnamed_call(n) or _head_name(n) == "D") and self.moves(n)}
        funcs -= {n.args[0] for n in funcs if _head_name(n) == "D"} - {n for a in list(sides) + self.given for n in self.outside_slopes(a)}
        funcs.add(self.q)
        limited = any(self.x in _names_in(p) and not _ast_has_head(p, _SAID_HEADS | {"Integrate"}) for p in self.given)
        normal = {self.q} | self.assumed_normal
        given = []
        for p in self.given:
            if _head_name(p) == "Equal" and p.args[1] == _ONE and self.over_all(p.args[0]) and p.args[0].args[0] in funcs:
                normal.add(p.args[0].args[0])
            else:
                given.append(p)
        table: List[Dict[Any, Any]] = [{} for _ in range(kinds)]
        # Every point counts for a stretch of the same width, since a density may be more than 1.
        width = wl.Sym("widthq")
        self.shown, self.scaled = {"widthq": "the width that each point stands for"}, []
        facts.append(_call("Greater", width, _ZERO))
        for i, f in enumerate(sorted(funcs, key=str)):
            names = [wl.Sym(f"o{i}c{k + 1}q") for k in range(kinds)]
            if f in normal:
                self.scaled.append([s.name for s in names])
            for k, s in enumerate(names):
                self.shown[s.name] = f"{self.written(f)} at point {k + 1}"
                table[k][f] = _call("Divide", s, _call("Times", width, _total(names))) if f in normal else s
                if f in self.positive or f in normal:
                    facts.append(_call("Greater", s, _ZERO))
                elif _head_name(f) != "D":
                    facts.append(_call("Element", s, wl.Sym("Reals")))
            if f in self.slopes_of_one:
                table[-1][f] = _call("Times", _MINUS, _total(names[:-1]))
        for k in range(kinds):
            table[k][self.x] = wl.Sym(f"xc{k + 1}q")
            self.shown[f"xc{k + 1}q"] = f"{self.written(self.x)} at point {k + 1}"
            if not limited:
                facts.append(_call("Element", table[k][self.x], wl.Sym("Reals")))

        def spread(node: Any) -> Any:
            if isinstance(node, wl.Lst):
                return wl.Lst(tuple(spread(a) for a in node.items))
            if not isinstance(node, wl.Call) or _is_name(node):
                return node
            if self.over_all(node):
                body = spread(node.args[0])
                return _call("Times", width, _total([_swapped(body, one) for one in table]))
            if _head_name(node) == "Integrate" and self.moves(node):
                raise _NoAverage()
            return wl.Call(node.head, tuple(spread(a) for a in node.args)) if node not in table[0] else node

        lost = [p for p in self.unused(sides) if p in given]
        for p in given:
            if _ast_has_head(p, _SAID_HEADS):
                continue
            if any(n == wl.Sym("Infinity") for n in _ast_walk(_swapped(p, {n: _ZERO for n in _ast_walk(p) if isinstance(n, wl.Lst)}))):
                continue
            if self.speaks(p):
                mean = _call("Integrate", _call("Times", self.q, self.x), self.x)
                if _head_name(p) == "Equal" and p.args[0] == mean and not self.moves(p.args[1]) and not limited and not isinstance(table[-1][self.x], wl.Call):
                    others = [_call("Times", _MINUS, width, one[self.q], one[self.x]) for one in table[:-1]]
                    table[-1][self.x] = _call("Divide", _total([p.args[1]] + others), _call("Times", width, table[-1][self.q]))
                    facts = [f for f in facts if f != _call("Element", wl.Sym(f"xc{kinds}q"), wl.Sym("Reals"))]
                else:
                    facts.append(p)
            elif self.x in _names_in(p):
                facts.extend(_swapped(p, one) for one in table)
            elif _head_name(p) != "ForAll":
                facts.append(p)
        facts = [spread(f) if self.speaks(f) else f for f in facts]
        facts += [_call("Greater", f, _ZERO) for f in self.positive if not self.moves(f)]
        asts, facts = self.renamed([spread(s) for s in sides], facts)
        if any(self.x in _names_in(a) for a in asts):
            raise _NoAverage()
        out = self.judged(asts, facts, lost, True, deadline)
        # Points say nothing of how f(x + 1) and f(x) are related under an integral, nor what the integral of a known function is.
        inside = [n.args[0] for a in sides for n in _ast_walk(a) if self.over_all(n)]
        if out["tag"] in _FAILING and (any(not any(m in funcs for m in _ast_walk(b)) for b in inside) or any(
                self.moves(a) and not _is_name(a) and _head_name(a) not in ("Alternatives", "Conditioned") for f in funcs if _is_unnamed_call(f) for a in f.args)):
            return {**_blank_answer(), "tag": "INCONCLUSIVE"}
        if out["tag"] == "COUNTEREXAMPLE":
            out = self.explained(out, sides, funcs, normal, deadline)
        return out

    assumed_normal: Set[Any] = frozenset()  # type: ignore[assignment]

    def outside_slopes(self, node: Any) -> Iterable[Any]:
        yield node
        if _head_name(node) != "D":
            for part in wl._parts_of(node):
                yield from self.outside_slopes(part)

    def explained(self, out: Dict[str, Any], sides: Sequence[Any], funcs: Set[Any], normal: Set[Any], deadline: float) -> Dict[str, Any]:
        if self.assumed_normal:
            return out
        # A name that stands for several densities, as p(w) and p(w, D), means nothing until something relates them.
        kinds: Dict[Any, Set[Any]] = {}
        every = {n for a in sides for n in _ast_walk(a) if _is_unnamed_call(n) and all(_is_name(b) or _head_name(b) in ("Alternatives", "Conditioned") for b in n.args)}
        for f in every:
            kinds.setdefault(f.head, set()).add(f)
        several = sorted((h for h, fs in kinds.items() if len(fs) > 1), key=str)
        if several and not self.known:
            kept = {k: v for k, v in out.items() if k not in ("at", "leftValue", "rightValue", "relation", "factor", "factorTeX")}
            return {**kept, "tag": "UNRELATED", "namesTeX": [self.tex(h) for h in several]}
        for f in sorted(funcs - normal, key=str):
            if _is_unnamed_call(f) and f in self.positive and f.args == (self.x,):
                self.assumed_normal = {f}
                try:
                    better = self.tried(sides, deadline)
                finally:
                    self.assumed_normal = frozenset()
                if better["tag"] == "NUMERIC_OK":
                    return {**out, "tag": "CONDITIONAL", "conditionProved": False, "conditionTeX": rf"\int {self.tex(f)} \, d{self.tex(self.x)} = 1"}
        return out


def _concrete_density(av: _Averages, sides: Sequence[Any], deadline: float) -> Dict[str, Any]:
    """Averages over a density that is written out, as ordinary integrals."""
    x, q = av.density
    low, high = _call("Times", _MINUS, wl.Sym("Infinity")), wl.Sym("Infinity")
    facts = []
    for p in av.given:
        if av.speaks(p):
            raise _NoAverage()
        if x not in _names_in(p):
            facts.append(p)
        elif _head_name(p) in ("Greater", "GreaterEqual", "Less", "LessEqual") and len(p.args) == 2 and p.args[0] == x and x not in _names_in(p.args[1]):
            if _head_name(p).startswith("Greater"):
                low = p.args[1]
            else:
                high = p.args[1]
        elif not (_head_name(p) == "Element" and p.args[1] == wl.Sym("Reals")) and not _ast_has_head(p, _SAID_HEADS):
            raise _NoAverage()
    over = wl.Lst((x, low, high))

    def put(node: Any) -> Any:
        if isinstance(node, wl.Lst):
            return wl.Lst(tuple(put(a) for a in node.items))
        if not isinstance(node, wl.Call) or _is_name(node):
            return node
        if _head_name(node) == "Expectation":
            return _call("Integrate", _call("Times", put(node.args[0]), q), over)
        if av.over_all(node):
            if node.args[1] != x and wl.Sym("Infinity") not in (over.items[1].args[1:] if _head_name(over.items[1]) == "Times" else ()):
                raise _NoAverage()
            return _call("Integrate", put(node.args[0]), over)
        return wl.Call(node.head, tuple(put(a) for a in node.args))

    whole = _run_single_pass([], facts, [{"left": _call("Integrate", q, over), "right": _ONE}], time.monotonic() + max(0.5, (deadline - time.monotonic()) / 2))[0]
    if whole["tag"] not in ("VERIFIED", "NUMERIC_OK"):
        raise _NoAverage("The density that the context gives does not integrate to 1, or SymPy could not tell. Nothing was tested.")
    asts = [put(s) for s in sides]
    return _run_single_pass([], facts, [{"claim": asts[0]} if len(asts) == 1 else {"left": asts[0], "right": asts[1]}], deadline)[0]


def _with_averages(definitions: Sequence[str], assumptions: Sequence[str], steps: Sequence[Dict[str, Any]], deadline: float) -> Dict[int, Dict[str, Any]]:
    """The answers for the steps with averages, and for those with integrals over the variable of a stated density."""
    def refused(why: str = "") -> Dict[str, Any]:
        if why == "NOTHING_RANDOM":
            return {**_blank_answer(), "tag": "NOTHING_RANDOM"}
        why = why or "SymPy could not work out this average. Wolfram may be able to."
        return {**_blank_answer(), "tag": "ERROR", "error": why, "reason": why}

    speaking = re.compile(r"\b(?:" + "|".join(sorted(_AVERAGE_HEADS | _SAID_HEADS)) + r")\s*\[")
    if not any(speaking.search(c) for c in list(definitions) + list(assumptions) + [str(v) for s in steps for v in s.values()]):
        return {}
    rules: List[wl.Rule] = []
    given: List[Any] = []
    broken = unread = False
    for c in definitions:
        try:
            r = wl.parse_rule_ast(c)
            # The names of averages are built in.
            if r is not None and not wl.says_nothing(r) and not (isinstance(r.lhs, wl.Sym) and r.lhs.name in _AVERAGE_HEADS):
                rules.append(r)
        except wl.WLParseError:
            broken = True
    broken = broken or any(r.index for r in rules) or wl.rules_are_circular(rules)
    for c in assumptions:
        try:
            given.extend(_and_parts(wl.substitute_ast(wl.parse_wl(c), [] if broken else rules)))
        except wl.WLParseError:
            broken = broken or bool(speaking.search(c))
            unread = True
    densities = [n for p in given for n in _ast_walk(p) if _head_name(n) == "RandomQuantity" and len(n.args) == 2 and _is_name(n.args[0]) and n.args[0] in _names_in(n.args[1])]
    out: Dict[int, Dict[str, Any]] = {}
    for index, st in enumerate(steps):
        try:
            raw = [wl.parse_wl(st[k]) for k in (("claim",) if st.get("claim") else ("left", "right")) if st.get(k)]
            if len(raw) == 1 and _head_name(raw[0]) == "Equal" and len(raw[0].args) == 2:
                raw = list(raw[0].args)
            sides = [wl.substitute_ast(a, [] if broken else rules) for a in raw]
            told = [p for e in st.get("equations") or [] for p in _and_parts(wl.substitute_ast(wl.parse_wl(e), [] if broken else rules))]
        except wl.WLParseError:
            continue
        inside = any(_ast_has_head(a, _AVERAGE_HEADS) for a in sides + told)
        over = any(_head_name(n) == "Integrate" and len(n.args) == 2 and n.args[1] in (d.args[0],) for a in sides for n in _ast_walk(a) for d in densities)
        if not inside and not over:
            continue
        if broken or st.get("tolerance") is not None or not sides:
            if inside:
                out[index] = refused()
            continue
        until = time.monotonic() + max(0.5, (deadline - time.monotonic()) / (len(steps) - index))
        # Something said of a named distribution can't be used, so nothing that differs may count.
        named = [p for p in given + told if _ast_has_head(p, {"Distributed"})]
        facts = [p for p in given + told if p not in named]
        try:
            av = _Averages(sides, facts)
            if av.density is not None and _is_unnamed_call(av.density[1]):
                av = _Densities(sides, facts)
                answer = av.answer(av.asts, until)
            elif av.density is not None:
                answer = _concrete_density(av, av.asts, until)
            else:
                answer = av.answer(av.asts, until)
        except _NoAverage as exc:
            if inside:
                out[index] = refused(str(exc))
            continue
        except (wl.WLParseError, ValueError, TypeError, AttributeError, KeyError, RecursionError):
            if inside:
                out[index] = refused()
            continue
        if (named or unread) and answer["tag"] in _FAILING:
            answer = {k: v for k, v in answer.items() if k not in ("at", "leftValue", "rightValue", "relation", "factor", "factorTeX", "conditionTeX")}
            answer.update({"tag": "UNREAD_ASSUMPTIONS", "unreadTeX": [t for t in map(av.tex, named[:2]) if t]})
        if not inside and answer["tag"] not in ("VERIFIED", "NUMERIC_OK", "COUNTEREXAMPLE"):
            continue
        shown = {x for a in av.asts for x in av.moving(a)}
        answer["randomTeX"] = [av.tex(x) for x in sorted(shown, key=str)]
        if av.density is not None:
            answer["densityTeX"] = [av.tex(av.density[1])]
        for k in ("usedLeft", "usedRight", "evaluated", "evaluatedResult", "workedTeX", "solvedTeX"):
            answer[k] = ""
        out[index] = answer
    return out


def _blank_answer() -> Dict[str, Any]:
    blank = {k: "" for k in ("statement", "decided", "evaluated", "evaluatedResult", "readLeft", "readRight", "usedLeft", "usedRight", "solvedTeX", "workedTeX")}
    return {"asWritten": False, "givenTeX": [], "seconds": 0, **blank}


_FAILING = {"COUNTEREXAMPLE", "FALSE", "CONDITIONAL", "FAILS_AT", "NOT_FOR_ALL"}


def _run_single_pass(
    defs_code: Sequence[str],
    assums_code: Sequence[str],
    steps_in: Sequence[Dict[str, Any]],
    deadline: float,
    settled: Optional[Dict[int, Dict[str, Any]]] = None,
    replaced: Optional[Dict[int, Any]] = None,
) -> List[Dict[str, Any]]:
    """One answer for each step. The facts and the sides may be ASTs. Steps that are settled already are only written as maths here.
    `replaced` has what some of the facts come to, such as those that name a distribution. They are shown as they were."""
    ctx = wl.WLContext()
    rng = random.Random(1)

    # Parse all ASTs first so running subscripts can be detected globally.
    # What can't be read costs only the steps it bears on: each keeps the message, and the rest are checked.
    def_asts = []
    lost_defs: List[Tuple[Set[str], str]] = []  # The names a definition that can't be read is about, or none if that is unclear.
    for code in defs_code:
        try:
            r = wl.parse_rule_ast(code)
        except wl.WLParseError as exc:
            lhs = code.split(":>")[0]
            try:
                lost_defs.append((_names_of(wl.parse_wl(lhs)) if ":>" in code else set(), str(exc)))
            except wl.WLParseError:
                lost_defs.append((set(), str(exc)))
            continue
        if r is not None:
            def_asts.append(r)
    assum_asts = []
    shown_instead: Dict[int, Any] = {}
    unread: List[Tuple[Optional[Set[str]], str, str]] = []  # Assumptions that can't be used: what they are about, as maths, and why.
    for code in assums_code:
        try:
            read = wl.parse_wl(code) if isinstance(code, str) else code
            # What is said of averages bears on the steps that have one, which are settled already. A named distribution limits
            # the values themselves, so it stays, and leaves a step open that fails at other values.
            about_averages = _ast_has_head(read, _AVERAGE_HEADS | _SAID_HEADS) and not _ast_has_head(read, {"Distributed"})
            shown_instead[len(assum_asts)] = read if about_averages else None
            if replaced and len(assum_asts) in replaced:
                shown_instead[len(assum_asts)] = read
                read, about_averages = replaced[len(assum_asts)], False
            assum_asts.append(wl.Sym("True") if about_averages else read)
        except wl.WLParseError as exc:
            unread.append((None, "", str(exc)))
            assum_asts.append(wl.Sym("True"))  # Keeps the places of the others.
    step_asts: List[Dict[str, Any]] = []
    all_raw_asts: List[Any] = [r.lhs for r in def_asts] + [r.rhs for r in def_asts] + list(assum_asts)

    def parsed(st: Dict[str, Any]) -> Dict[str, Any]:
        entry: Dict[str, Any] = {"tolerance": st.get("tolerance")}
        if st.get("equations"):
            entry["equations"] = [wl.parse_wl(e) for e in st["equations"]]
            all_raw_asts.extend(entry["equations"])
        if st.get("claim"):
            entry["claim"] = wl.parse_wl(st["claim"]) if isinstance(st["claim"], str) else st["claim"]
            all_raw_asts.append(entry["claim"])
        if st.get("left"):
            entry["left"] = wl.parse_wl(st["left"]) if isinstance(st["left"], str) else st["left"]
            all_raw_asts.append(entry["left"])
        if st.get("right"):
            entry["right"] = wl.parse_wl(st["right"]) if isinstance(st["right"], str) else st["right"]
            all_raw_asts.append(entry["right"])
        # A claim that is an equation is checked as its two sides, as in check.wl.
        claim = entry.get("claim")
        if isinstance(claim, wl.Call) and isinstance(claim.head, wl.Sym) and claim.head.name == "Equal" and len(claim.args) == 2 and "left" not in entry:
            del entry["claim"]
            entry["left"], entry["right"] = claim.args
        return entry

    for st in steps_in:
        try:
            step_asts.append(parsed(st))
        except wl.WLParseError as exc:
            step_asts.append({"tolerance": None, "error": str(exc)})
    for i, answer in (settled or {}).items():
        step_asts[i]["settled"] = answer

    # A definition of an indexed quantity holds for every index, and is written out for those that are used.
    shown_defs = len(def_asts)
    def_asts = wl.expand_indexed(def_asts, assum_asts, [a for st in step_asts for k in ("left", "right", "claim") if k in st for a in [st[k]]]
                                 + [e for st in step_asts for e in st.get("equations", [])])
    all_raw_asts.extend([r.lhs for r in def_asts[shown_defs:]] + [r.rhs for r in def_asts[shown_defs:]])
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
    shown_rules: List[wl.Rule] = [
        wl.Rule(
            lhs=ctx.normalize_subscript_key(r.lhs),
            params=r.params,
            rhs=ctx.normalize_subscript_key(r.rhs),
        )
        for r in def_asts
    ]
    # f(x) = f says nothing, and would only run in a circle.
    rules = [r for r in shown_rules if not wl.says_nothing(r)]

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
    # Partition assumptions into scalar vs matrix/operator so consistency checks don't choke on Matrices[...] or *MatrixQ
    declared_mat_vec = _ast_declared_mat_vec_syms(norm_assums)
    mat_assum_asts = [wl.substitute_ast(a, all_rules) for a in norm_assums if _ast_is_mat_or_op(a, declared_mat_vec)]
    scalar_assum_asts = [a for a in norm_assums if not _ast_is_mat_or_op(a, declared_mat_vec)]
    # Exclude matrix/vector/operator assumption symbols from scalar assumption map
    scalar_assump_map = {k: v for k, v in assump_map.items() if k not in declared_mat_vec}

    # Extract domain assumptions for Symbol creation
    direct_clash = _symbol_assumptions_clash(scalar_assump_map)
    mat_clash = _check_mat_assum_clash(mat_assum_asts)
    if direct_clash or mat_clash:
        ctx.rebuild_symbols_with_assumptions({})
        assum_parts = []
        assum_state, trusted_parts = "clash", []
    else:
        ctx.rebuild_symbols_with_assumptions(scalar_assump_map)
        # Build SymPy scalar assumption list (with definitions substituted)
        assum_parts = []
        if not circular:
            for a in (part for whole in scalar_assum_asts for part in _and_parts(whole)):
                sub_a = wl.substitute_ast(a, all_rules)
                try:
                    sp_a = ctx.to_sympy(sub_a, evaluate=True)
                    assum_parts.extend(_flatten_and(sp_a))
                except Exception:
                    try:
                        said = ctx.format_latex(ctx.to_sympy(a, evaluate=False))
                    except Exception:
                        said = ""
                    unread.append((_names_of(sub_a), said or _plain_tex(a), ""))
        assum_state, trusted_parts = _check_assumptions_consistency(assum_parts, rng, scalar_assump_map) if (not circular and assum_parts) else ("fine", [])

    # Build defsTeX & assumTeX using raw (unsubstituted) ASTs
    defs_tex: List[str] = []
    for r in shown_rules[:shown_defs]:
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
    for i, a in enumerate(norm_assums):
        try:
            a = ctx.normalize_subscript_key(shown_instead.get(i) or a)
            assum_tex.append(r",\; ".join(ctx.format_latex(ctx.to_sympy(part, evaluate=False)) for part in _and_parts(a)))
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

    def _iterator_names(node: Any) -> Set[str]:
        """The variables that the integrals, sums and products in an AST run over."""
        out: Set[str] = set()
        if isinstance(node, wl.Call):
            if isinstance(node.head, wl.Sym) and node.head.name in ("Integrate", "NIntegrate", "Sum", "NSum", "Product", "NProduct"):
                for r in node.args[1:]:
                    if isinstance(r, wl.Lst) and r.items and isinstance(r.items[0], wl.Sym):
                        out.add(r.items[0].name)
                    elif isinstance(r, wl.Sym):
                        out.add(r.name)
            out |= _iterator_names(node.head)
            for a in node.args:
                out |= _iterator_names(a)
        elif isinstance(node, wl.Lst):
            for item in node.items:
                out |= _iterator_names(item)
        return out

    def _uses_matrices_or_operators(node: Any) -> bool:
        if isinstance(node, wl.Call):
            if isinstance(node.head, wl.Sym) and node.head.name in _ALL_MAT_OP_HEADS:
                return True
            return _uses_matrices_or_operators(node.head) or any(_uses_matrices_or_operators(a) for a in node.args)
        if isinstance(node, wl.Lst):
            return any(_uses_matrices_or_operators(item) for item in node.items)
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

        for ast in step_raw + [r.rhs for r in used_rules]:
            free_raw_names += sorted(_iterator_names(ast) - set(free_raw_names) - needed_rule_names - defined_consts)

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
            if "left" in st and "right" in st and not _is_plain_symbol(ctx.to_sympy(wl.substitute_ast(st["left"], all_rules), evaluate=False)):
                eq_py = ", ".join(builder.emit_expr(ea, 0, tvm) for ea in eq_asts_local)
                left_py = builder.emit_expr(st["left"], 0, tvm)
                right_py = builder.emit_expr(st["right"], 0, tvm)
                lines.append("")
                lines.append(f"eqs = [{eq_py}]")
                check_line = (f"all({builder.use_sympy('simplify')}((({left_py}) - ({right_py})).subs(s)) == 0 "
                              f"for s in {builder.use_sympy('solve')}(eqs, dict=True))")
                lines.append(f"print({check_line})" if print_expr else check_line)
            elif "left" in st and "right" in st:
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
        # Integration and summation variables have to be declared too, or the script does not run.
        for ast in all_raw + [r.rhs for r in rules]:
            sym_names_set.update(_iterator_names(ast))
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
        script = (header + "\n\n" + "\n".join(body_lines).strip()) if header else "\n".join(body_lines).strip()
        # Matrices and operators are tested in ways a short script cannot repeat, and the plain symbols
        # above do not stand for them. The expressions are listed, not run.
        if any(_uses_matrices_or_operators(a) for a in all_raw + list(norm_assums) + [r.rhs for r in rules]):
            note = ["# Quod checked this with matrix and operator tests of its own, which a short SymPy",
                    "# script cannot repeat. The expressions are listed here and are not run.", ""]
            return "\n".join(note + [f"# {line}" if line else "#" for line in script.splitlines()])
        return script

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

        if st.get("settled"):
            return {**st["settled"], "readLeft": read_left, "readRight": read_right, "givenTeX": given_tex}
        if circular:
            return make_answer("CIRCULAR")
        if assum_state == "clash":
            return make_answer("CONTRADICTORY")
        if time.monotonic() > deadline:
            return make_answer("OUT_OF_TIME")

        # Route non-commuting operator algebra to Engine A and abstract matrix/vector steps to Engine B.
        # Also handle LLM plans that list commutator/anticommutator or matrix-property relations inside step.equations.
        sub_left = wl.substitute_ast(st["left"], all_rules) if "left" in st else None
        sub_right = wl.substitute_ast(st["right"], all_rules) if "right" in st else None
        sub_claim = wl.substitute_ast(st["claim"], all_rules) if is_claim else None
        sub_eq_asts = [wl.substitute_ast(ea, all_rules) for ea in eq_asts]
        local_mat_assums = list(mat_assum_asts) + [ea for ea in sub_eq_asts if _ast_is_mat_or_op(ea, declared_mat_vec)]
        step_asts_list = [x for x in (sub_left, sub_right, sub_claim) if x is not None]
        if any(_slopes_by_term(x, [p for a in norm_assums for p in _and_parts(a)]) for x in step_asts_list + sub_eq_asts):
            return make_answer("INCONCLUSIVE")
        if step_asts_list:
            nc_assums = [a for a in local_mat_assums if _ast_has_head(a, _NC_HEADS)]
            nc_syms: Set[str] = set()
            def _collect_nc_syms(node: Any) -> None:
                if isinstance(node, wl.Call) and isinstance(node.head, wl.Sym) and node.head.name in _NC_HEADS:
                    for arg in node.args:
                        nc_syms.update(wl._collect_ast_symbols(arg, ctx, set()))
                elif isinstance(node, wl.Call):
                    for arg in node.args:
                        _collect_nc_syms(arg)
                elif isinstance(node, wl.Lst):
                    for item in node.items:
                        _collect_nc_syms(item)
            for na in nc_assums:
                _collect_nc_syms(na)
            step_syms: Set[str] = set()
            for sx in step_asts_list:
                step_syms.update(wl._collect_ast_symbols(sx, ctx, set()))
            has_nc = any(_ast_has_head(x, _NC_HEADS) for x in step_asts_list) or bool(step_syms & nc_syms)
            # Two sides that only the definitions make alike restate one.
            if has_nc and is_equation and not eq_asts and sub_left == sub_right and st["left"] != st["right"]:
                return make_answer("BY_DEFINITION")
            if has_nc:
                return _check_noncommutative_step(
                    sub_left, sub_right, is_equation,
                    local_mat_assums, assum_parts, assump_map,
                    ctx, rng, deadline, assum_state, make_answer,
                )
            if not eq_asts or any(_ast_is_mat_or_op(ea, declared_mat_vec) for ea in sub_eq_asts):
                has_mat = any(_ast_has_abstract_matrix(x, declared_mat_vec) for x in step_asts_list)
                if has_mat and not any(_ast_has_head(x, {"Integrate", "Sum", "Product", "Limit", "Series"}) for x in step_asts_list):
                    return _check_matrix_step(
                        sub_left, sub_right, sub_claim, is_equation, tol,
                        local_mat_assums, assum_parts, assump_map,
                        ctx, rng, deadline, assum_state, make_answer,
                        [ea for ea in sub_eq_asts if not _ast_is_mat_or_op(ea, declared_mat_vec)],
                    )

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
                pieces = _parts_of(assum_parts, vars_list, [], assump_map, rng, deadline)
                if pieces is not None:
                    ok = ok if pieces.all else 0
                    for pt in pieces.points:
                        vals = [_eval_numeric(d, pt) for d in diffs]
                        if any(v is None or isinstance(v, list) for v in vals):
                            ok = ok if _has_no_value(diffs, pt) else 0
                        elif all(abs(v) <= mpmath.mpf("1e-9") for v in vals):
                            ok += 1 if ok else 0
                        else:
                            wrong = next(k for k, v in enumerate(vals) if abs(v) > mpmath.mpf("1e-9"))
                            used_left, used_right, eval_out = ctx.format_display(diffs[wrong]), "0", "False"
                            return make_answer("COUNTEREXAMPLE", {
                                "at": ", ".join(f"{ctx.format_display(k)} = {_format_mp(_mp_eval(v))}" for k, v in pt.items() if k in vars_list),
                                "leftValue": _format_mp(vals[wrong]), "rightValue": "0"})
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
                tied = _ties_variables([wl.substitute_ast(st["left"], all_rules), wl.substitute_ast(st["right"], all_rules)],
                                       sub_eq_asts, ctx)
                # The left side as written: an integral that comes to a bare symbol is no name to solve for.
                if not _is_plain_symbol(lhs_raw) or not _is_plain_symbol(ctx.to_sympy(wl.substitute_ast(st["left"], all_rules), evaluate=False)):
                    # Nothing to solve for: the sides are compared where the equations hold.
                    side_asts = [wl.substitute_ast(st["left"], all_rules), wl.substitute_ast(st["right"], all_rules)]
                    # A matrix known by name is not a number.
                    if any(wl._collect_ast_symbols(a, ctx, set()) & declared_mat_vec for a in side_asts + sub_eq_asts):
                        return make_answer("INCONCLUSIVE")
                    if tied:
                        return make_answer("INCONCLUSIVE")
                    tag, extra = _under_equations(worked_eqs + [sp.Eq(1, 0, evaluate=False)] if auto_false else worked_eqs,
                                                  assum_parts, lhs_raw, rhs_expr, assump_map, tol, ctx, rng, deadline)
                    if tag == "VERIFIED":
                        statement, _ = _build_pure_sympy_block(st)
                        asked, decided = True, "True"
                        if assum_state != "fine":
                            tag = "UNSURE_ASSUMPTIONS"
                    elif tag in ("COUNTEREXAMPLE", "CONDITIONAL") and assum_state != "fine":
                        return make_answer("INCONCLUSIVE")
                    return make_answer(tag, extra)
                name = lhs_raw

                # Choose auxiliary unknowns to eliminate alongside `name`
                formula_vars = set(_free_vars([rhs_expr]))
                eq_vars = [v for v in _free_vars(worked_eqs) if v not in formula_vars and v != name]
                import itertools
                need_aux = max(0, len(worked_eqs) - 1)
                best_sol = None
                best_all: List[Dict[Any, Any]] = []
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
                                    best_all = [s for s in sol if name in s and not (s[name].free_symbols & set(unknowns))]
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

                # A solution that an assumption rules out, as a = -2 where a > 0, is not one.
                def excluded(solution: Dict[Any, Any]) -> bool:
                    return any(c.xreplace(solution) is sp.false for c in assum_parts if isinstance(c, sp.core.relational.Relational)) or any(
                        _declared_excludes(k, v, assump_map) for k, v in solution.items())
                allowed = [s for s in best_all if not excluded(s)]
                if not allowed:
                    return make_answer("INCONCLUSIVE")
                agreeing = [_simplify_zero(sp.simplify(s[name] - rhs_expr), timeout_s=min(5.0, max(0.5, deadline - time.monotonic()))) is True
                            for s in allowed]
                agrees = all(agreeing)
                # The Lambert function that SymPy solves with is one of two.
                signs_of = assump_map.get(name.name, {})
                partial = any(s[name].has(sp.LambertW) for s in allowed) and not (signs_of.get("positive") or signs_of.get("nonnegative"))
                # Where the equations leave the name several values, they are all compared, each with the values that it goes with.
                if partial or len(best_all) > 1 and not agrees:
                    if tied or auto_false:
                        return make_answer("INCONCLUSIVE")
                    if any(wl._collect_ast_symbols(a, ctx, set()) & declared_mat_vec for a in [st["right"]] + sub_eq_asts):
                        return make_answer("INCONCLUSIVE")
                    tag, extra = _under_equations(worked_eqs, assum_parts, name, rhs_expr, assump_map, tol, ctx, rng, deadline, name=name)
                    if tag == "VERIFIED":
                        decided = "True"
                        tag = "VERIFIED" if assum_state == "fine" else "UNSURE_ASSUMPTIONS"
                    elif tag in ("COUNTEREXAMPLE", "CONDITIONAL") and assum_state != "fine":
                        tag, extra = "INCONCLUSIVE", {}
                    return make_answer(tag, {**extra, "_aux_vars": best_aux})
                best_sol = allowed[0][name]
                if agrees:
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
                # What was worked out as if two symbols were free of each other says nothing at any values.
                # It may hold only for some signs: a condition is named only where it is seen to work, with the name as one of the
                # quantities.
                def by_signs() -> Optional[Dict[str, Any]]:
                    if tied or auto_false or assum_state != "fine":
                        return None
                    tag, extra = _under_equations(worked_eqs, assum_parts, name, rhs_expr, assump_map, tol, ctx, rng, deadline)
                    return make_answer(tag, {**extra, "_aux_vars": best_aux}) if tag in ("CONDITIONAL", "COUNTEREXAMPLE") else None
                for _ in range(0 if tied else 10 if own else 1):
                    pt = _draw_point(vars_list, assump_map, rng)
                    # What was solved for has the value the equations give it, not one drawn for it.
                    solved_at = {k: v.xreplace({q: _as_fractions(w) for q, w in pt.items() if q not in allowed[0]}) for k, v in allowed[0].items()}
                    checked_at = {**pt, **solved_at}
                    if any(_declared_excludes(k, v, assump_map) for k, v in solved_at.items()):
                        continue
                    if all(_eval_pred(p, checked_at) is not False for p in assum_parts):
                        lv = _eval_numeric(lhs_expr, pt)
                        rv = _eval_numeric(rhs_expr, pt)
                        ok = _compare_numeric(lv, rv, tolerance=tol)
                        if ok is False:
                            signed_only = by_signs()
                            if signed_only is not None and signed_only["tag"] == "CONDITIONAL":
                                return signed_only
                            diag = _diagnose_counterexample(lhs_expr, rhs_expr, lv, rv, own, vars_list, assump_map, assum_parts, rng, ctx)
                            extra = {
                                "at": ", ".join(f"{ctx.format_display(k)} = {mpmath.nstr(mpmath.re(v), 6)}" for k, v in pt.items() if k in own),
                                "leftValue": _format_mp(lv),
                                "rightValue": _format_mp(rv),
                                "_aux_vars": best_aux,
                            }
                            extra.update(diag)
                            return make_answer("COUNTEREXAMPLE", extra)
                # Wrong only at values that meet the equations and the assumptions, and none were found.
                signed_only = by_signs()
                if signed_only is not None:
                    return signed_only
                decided = ""
                return make_answer("INCONCLUSIVE", {"_aux_vars": best_aux})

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
            # Tested with numbers: positive values, then either sign for what is stated to be real, then for what has no domain stated.
            vars_list = _free_vars([claim_expr] + assum_parts)
            own = _free_vars([claim_expr])
            def sign_open(v: sp.Symbol) -> bool:
                props = assump_map.get(v.name, {})
                return not any(props.get(k) for k in ("positive", "negative", "nonnegative", "nonpositive"))
            def real(v: sp.Symbol) -> bool:
                props = assump_map.get(v.name, {})
                return bool(props.get("real") or props.get("integer"))
            signed = [v for v in own if sign_open(v) and real(v)]
            undeclared = [v for v in own if sign_open(v) and not real(v)]

            def attempt(flips: List[sp.Symbol], held: Set[sp.Symbol]) -> Tuple[int, Optional[Tuple[Dict[sp.Symbol, Any], List[sp.Symbol]]]]:
                """Points at which the claim holds, up to the first at which it fails."""
                groups: List[List[sp.Symbol]] = [[f] for f in flips] + ([list(flips)] if len(flips) != 1 else [])
                # With x > y, x is negative only where y is, though the claim does not speak of y.
                beside = [v for v in vars_list if v not in own and sign_open(v) and (real(v) or not held)]
                if flips and beside:
                    groups += [g + beside for g in groups]
                held_points: List[Dict[sp.Symbol, Any]] = []
                until = min(deadline, time.monotonic() + 6.0)
                def fails(pt: Dict[sp.Symbol, Any], exactly: bool = False) -> bool:
                    if exactly:
                        if any(_claim_truth(p, pt, True) is not True and _eval_pred(p, pt) is not True for p in assum_parts):
                            return False
                    elif any(_eval_pred(p, pt) is False for p in assum_parts):
                        return False
                    told = _claim_truth(claim_expr, pt, exactly)
                    if told:
                        held_points.append(pt)
                    return told is False
                wanted = max(12, len(groups)) if vars_list else 1
                for k in range(4 * wanted if vars_list else 1):
                    if len(held_points) >= wanted or time.monotonic() > until:
                        break
                    pt = _draw_point(vars_list, assump_map, rng, flipped=frozenset(groups[k % len(groups)]))
                    if fails(pt):
                        return len(held_points), (pt, groups[k % len(groups)])
                starts = held_points[:6]
                if vars_list and not claim_expr.atoms(sp.Integral, sp.Sum, sp.Product):
                    for flipped in [frozenset(flips)] if flips else [frozenset()]:
                        for pt in _far_points([claim_expr] + assum_parts, vars_list, assump_map, rng, flipped=flipped):
                            if time.monotonic() > until:
                                break
                            if fails(pt):
                                return len(held_points), (pt, list(flipped))
                    for pt in _plain_points(claim_expr, vars_list, assump_map, rng, held):
                        if time.monotonic() > until:
                            break
                        if fails(pt, exactly=True):
                            return len(held_points), (pt, [v for v in own if pt[v] < 0])
                    pt = _search_for_failure(claim_expr, starts, vars_list, assump_map, assum_parts, held, min(until, time.monotonic() + 1.5))
                    if pt is not None:
                        return len(held_points), (pt, [v for v in own if pt[v] < 0])
                return len(held_points), None

            def failing(pt: Dict[sp.Symbol, Any]) -> Dict[str, Any]:
                info: Dict[str, Any] = {"relation": "claim", "leftValue": "", "rightValue": "",
                                        "at": ", ".join(f"{ctx.format_display(k)} = {_format_mp(_mp_eval(v))}" for k, v in pt.items() if k in own)}
                if isinstance(claim_expr, sp.core.relational.Relational):
                    values = [_exact_value(e, pt) for e in (claim_expr.lhs, claim_expr.rhs)]
                    if None in values:
                        values = [_eval_numeric(e, pt) for e in (claim_expr.lhs, claim_expr.rhs)]
                    if None not in values:
                        info.update(_format_pair(*values))
                return info

            counts = []
            stages = [([], False)] + ([(signed, False)] if signed else []) + ([(undeclared + signed, True)] if undeclared else [])
            for flips, beyond in stages:
                # Until their own turn, symbols with no domain stated are kept positive.
                count, bad = attempt(flips, set() if beyond else set(undeclared))
                counts.append(count)
                if bad is None:
                    continue
                eval_out = "False"
                info = failing(bad[0])
                blamed = [v for v in bad[1] if v in undeclared]
                if beyond and blamed and any(counts[:-1]):
                    def at_zero(v: sp.Symbol) -> bool:
                        points = [{**_draw_point(vars_list, assump_map, rng), v: sp.Integer(0)} for _ in range(4)]
                        return all(_claim_truth(claim_expr, pt, True) is True for pt in points)
                    cond = sp.And(*[(sp.Ge if at_zero(v) else sp.Gt)(v, 0, evaluate=False) for v in blamed], evaluate=False)
                    info.update({"condition": ctx.format_display(cond), "conditionTeX": ctx.format_latex(cond), "conditionProved": False})
                    return make_answer("CONDITIONAL", info)
                return make_answer("COUNTEREXAMPLE" if assum_state == "fine" else "INCONCLUSIVE", info)
            pieces = _parts_of(assum_parts, own, [], assump_map, rng, deadline, sides=[claim_expr])
            below = False
            if pieces is not None:
                told = []
                for pt in pieces.points + pieces.far:
                    truth = _with_timeout(1.0, lambda: _claim_truth(claim_expr, pt, True)) if time.monotonic() < deadline else None
                    told.append((_claim_truth(claim_expr, pt) if truth is None else truth, pt))
                wrong = [pt for truth, pt in told if truth is False]
                if wrong:
                    eval_out = "False"
                    lacking = [[v for v in undeclared if _mp_eval(pt[v]) < 0] for pt in wrong]
                    # Only at negative values of what nothing states a sign of: it holds where they are positive.
                    if all(lacking) and any(counts):
                        blamed = [v for v in undeclared if any(v in one for one in lacking)]
                        kept = [truth for truth, pt in told if all(_mp_eval(pt[v]) > 0 for v in blamed)]
                        if kept and all(kept) and pieces.all:
                            cond = sp.And(*[sp.Gt(v, 0, evaluate=False) for v in blamed], evaluate=False)
                            return make_answer("CONDITIONAL", {**failing(wrong[0]), "condition": ctx.format_display(cond),
                                                               "conditionTeX": ctx.format_latex(cond), "conditionProved": False})
                    # A point that meets every assumption also shows that they do not contradict each other.
                    return make_answer("COUNTEREXAMPLE", failing(wrong[0]))
                counts = counts + [len(told)] if any(counts) and pieces.all and all(truth for truth, _ in told) else [0]
                below = any(_mp_eval(pt[v]) < 0 for _, pt in told for v in signed + undeclared)
            if sum(counts) > 0:
                total = sum(counts)
                eval_out = f"True (sampled at {total} point{'s' if total != 1 else ''})"
                return make_answer("NUMERIC_OK", {"points": total, "only": "positive" if not below and len(stages) > 1 and not any(counts[1:]) else ""})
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

        def zeros(like: Any) -> Any:
            return [zeros(a) for a in like] if isinstance(like, list) else sp.Integer(0)

        # A list set equal to 0 is a list of zeros.
        if isinstance(lhs_expr, list) and rhs_expr == 0:
            rhs_expr = zeros(lhs_expr)
        elif isinstance(rhs_expr, list) and lhs_expr == 0:
            lhs_expr = zeros(rhs_expr)
        used_left = ctx.format_display(lhs_expr)
        used_right = ctx.format_display(rhs_expr)

        # Evaluate integrals/sums symbolically with timeout; keep inert on failure/timeout
        def try_doit(e: Any) -> Any:
            if not hasattr(e, "atoms") or not e.atoms(sp.Integral, sp.Sum, sp.Product):
                return e
            res = _with_timeout(min(5.0, max(0.5, deadline - time.monotonic())), lambda: e.doit(), default=e)
            # SymPy often can't put a number to a Meijer G-function. The integral itself can be tested.
            return e if hasattr(res, "has") and res.has(sp.meijerg) else res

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

        # Sums, products and integrals of what is known only by name go by general rules.
        whole_step = [lhs_sub_ast, rhs_sub_ast]
        if tol is None and isinstance(lhs_expr, sp.Expr) and isinstance(rhs_expr, sp.Expr) and (lhs_expr - rhs_expr).atoms(sp.Sum, sp.Integral, sp.Product) \
                and not any(_ast_has_abstract_matrix(a, declared_mat_vec) or wl._collect_ast_symbols(a, ctx, set()) & declared_mat_vec for a in whole_step):
            unfinished = bool(_atoms_of([lhs_eval, rhs_eval], sp.Sum, sp.Integral, sp.Product))
            ruled = _with_timeout(min(8.0, max(0.5, deadline - time.monotonic())), lambda: _by_rules(lhs_expr, rhs_expr, assum_parts, rng)) or {}
            if "proved" in ruled:
                eval_out = "True"
                return make_answer("VERIFIED" if assum_state == "fine" else "UNSURE_ASSUMPTIONS")
            if "differs" in ruled and unfinished:
                eval_out = "False"
                values, both = ruled["differs"]
                heads = list(dict.fromkeys(k.func for k, _ in values if not k.is_Symbol))
                # Outside the f-string, since Python before 3.12 takes no backslash there.
                shown = [(re.sub(r"__rsub_(.*?)__[(](.*)[)]", r"\1_\2", ctx.format_display(k)), v) for k, v in values]
                return make_answer("NOT_FOR_ALL", {
                    "at": ", ".join(f"{name} = {v if v.is_Integer else _format_mp(_mp_eval(v))}" for name, v in shown),
                    **_format_pair(_mp_eval(both[0]), _mp_eval(both[1])),
                    "namesTeX": [ctx.format_latex(ctx.get_symbol(re.sub(r"^__rsub_(.*)__$", r"\1", h.__name__))) for h in heads],
                    "withTeX": [],
                })
            # What is said of a sum was judged with the sums written out, as an Implies about one.
            if "agrees" in ruled and unfinished and _parts_of([p for p in assum_parts if not _atoms_of(p, sp.Sum, sp.Product)], _free_vars([lhs_eval, rhs_eval]), [], assump_map, rng, deadline, few=True,
                                                              sides=[lhs_eval, rhs_eval]) is None:
                eval_out = f"True (written out {ruled['agrees']} times)"
                return make_answer("NUMERIC_OK", {
                    "points": ruled["agrees"], "only": ruled["only"], "domainKind": "terms",
                    "sizesTeX": [", ".join(f"{ctx.format_latex(k)}={v}" for k, v in size) for size in ruled["sizes"] if size],
                })

        # A rule for derivatives of unnamed functions must hold for the simplest ones too.
        if tol is None and isinstance(lhs_eval, sp.Expr) and isinstance(rhs_eval, sp.Expr) and not _atoms_of([lhs_eval, rhs_eval], sp.Integral, sp.Sum, sp.Product, sp.Limit) \
                and any(d.atoms(sp.core.function.AppliedUndef) for d in _atoms_of([lhs_eval, rhs_eval], sp.Derivative)):
            if assum_state == "fine" and _with_timeout(min(3.0, max(0.5, (deadline - time.monotonic()) / 4)), lambda: _by_slopes(lhs_eval - rhs_eval, assum_parts), default=False):
                eval_out = "True"
                return make_answer("VERIFIED")
            seen = _with_timeout(min(5.0, max(0.5, (deadline - time.monotonic()) / 4)), lambda: _by_example(lhs_eval, rhs_eval, assum_parts, assump_map, rng))
            if seen is not None and assum_state != "clash":
                eval_out = "False"
                with_tex, used = [], set()
                for f, body in seen["functions"]:
                    # Written with the arguments that the function has in the step.
                    here = min((a for a in seen["applied"] if a.func == f.func), key=lambda a: len(str(a)))
                    with_tex.append(f"{ctx.format_latex(here)} = {ctx.format_latex(body.subs(dict(zip(f.args, here.args)), simultaneous=True))}")
                    used.add(f.func)
                return make_answer("NOT_FOR_ALL", {
                    "at": ", ".join(f"{ctx.format_display(k)} = {_format_mp(_mp_eval(sp.sympify(v)))}" for k, v in sorted(seen["point"].items(), key=str)),
                    **_format_pair(*seen["values"]),
                    "namesTeX": sorted(ctx.latex_names.get(f.__name__) or _ident_latex_name(f.__name__) for f in used),
                    "withTeX": with_tex,
                })

        # Away from its point a delta function is 0 on both sides, whatever stands in front of it, so numbers show nothing.
        deltas = _atoms_of([lhs_eval, rhs_eval], sp.DiracDelta)
        if deltas and tol is None:
            if isinstance(lhs_eval, sp.Expr) and isinstance(rhs_eval, sp.Expr) and assum_state == "fine" and _with_timeout(
                    3.0, lambda: _deltas_agree(lhs_eval - rhs_eval, assump_map), default=False):
                eval_out = "True"
                return make_answer("VERIFIED")
            return make_answer("DELTA")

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
        neg_only: Set[sp.Symbol] = {v for v in vars_list if assump_map.get(v.name, {}).get("negative") or assump_map.get(v.name, {}).get("nonpositive")}
        pos_only: Set[sp.Symbol] = {v for v in vars_list if assump_map.get(v.name, {}).get("positive") or assump_map.get(v.name, {}).get("nonnegative")}
        open_vars = [v for v in own if v not in reals and v not in counted]
        signed_vars = [v for v in own if v in reals and v not in counted and v not in neg_only and v not in pos_only]

        def both_at(pt: Dict[sp.Symbol, Any], value: Any) -> Tuple[Any, Any, Optional[bool]]:
            """Both sides at a point and whether they agree. Two matrices are worked out at once, which is much faster, and one entry
            at a time only where that finds them to differ or gives nothing."""
            if isinstance(lhs_eval, (list, sp.MatrixBase)) and isinstance(rhs_eval, (list, sp.MatrixBase)):
                lv, rv = _table_value(lhs_eval, pt), _table_value(rhs_eval, pt)
                if lv is not None and rv is not None and _compare_numeric(lv, rv, tolerance=tol):
                    return lv, rv, True
            lv, rv = value(lhs_eval, pt), value(rhs_eval, pt)
            return lv, rv, _compare_numeric(lv, rv, tolerance=tol)

        def sample(flips: Sequence[sp.Symbol], turned: Sequence[sp.Symbol]) -> Tuple[int, Optional[Tuple[Dict[sp.Symbol, Any], List[sp.Symbol], Any, Any]]]:
            if flips:
                groups: List[List[sp.Symbol]] = [[f] for f in flips] + [list(flips)]
                # With x > y, x is negative only where y is, though the step does not speak of y.
                beside = [v for v in vars_list if v not in own and v not in neg_only and v not in pos_only and (v in reals or any(f in open_vars for f in flips))]
                if beside:
                    groups += [g + beside for g in groups]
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
                lv, rv, ok = both_at(pt, _eval_numeric)
                if ok is False and rough and tol is None and isinstance(diff, sp.Expr):
                    ok = bool(abs(lv - rv) <= mpmath.mpf("1e-9") * (_term_size(lhs_eval, pt) + _term_size(rhs_eval, pt)))
                if ok is None:
                    continue
                if ok:
                    count += 1
                    if count == 1 and not rough and tol is None and isinstance(diff, sp.Expr) and _with_timeout(1.0, lambda: _surely_nonzero(diff, pt), default=False):
                        exact = _exact_value(lhs_eval, pt), _exact_value(rhs_eval, pt)
                        if None not in exact:
                            return 0, (pt, [v for v in grp if v in own], *exact)
                else:
                    return count, (pt, [v for v in grp if v in own], lv, rv)
            if turned or rough or not own:
                return count, None
            t_end = time.monotonic() + min(4.0, max(0.5, deadline - time.monotonic()))
            for flipped in [frozenset()] + ([frozenset(flips)] if flips else []):
                for pt in _far_points([lhs_eval, rhs_eval] + assum_parts, vars_list, assump_map, rng, flipped=flipped):
                    if time.monotonic() > t_end:
                        return count, None
                    if any(_eval_pred(p, pt) is False for p in assum_parts):
                        continue
                    lv, rv, ok = both_at(pt, _exact_value)
                    if ok:
                        count += 1
                    elif ok is False:
                        return count, (pt, list(flipped), lv, rv)
            return count, None

        def point_info(bad: Tuple[Dict[sp.Symbol, Any], List[sp.Symbol], Any, Any]) -> Dict[str, str]:
            pt, _, lv, rv = bad
            return {
                "at": "" if not own else ", ".join(
                    f"{ctx.format_display(k)} = {_format_mp(_mp_eval(v) or v)}"
                    for k, v in pt.items() if k in own
                ),
                **_format_pair(lv, rv),
            }

        def cond_info(syms: Sequence[sp.Symbol], kind: str) -> Dict[str, Any]:
            if kind == "nonneg":
                # Zero is allowed only where the sides are seen to agree at it.
                def at_zero(s: sp.Symbol) -> bool:
                    points = [{**_draw_point(vars_list, assump_map, rng, flipped=frozenset(v for v in vars_list if v not in own and rng.random() < 0.5)),
                               s: sp.Integer(0)} for _ in range(12)]
                    points = [pt for pt in points if all(_eval_pred(p, pt) is not False for p in assum_parts)]
                    return not assump_map.get(s.name, {}).get("nonzero") and bool(points) and all(_compare_numeric(_eval_numeric(lhs_eval, pt), _eval_numeric(rhs_eval, pt), tolerance=tol) for pt in points)
                strict = [s for s in syms if not at_zero(s)]
                parts = [sp.Gt(s, 0) if s in strict else sp.Ge(s, 0) for s in syms]
                cond = sp.And(*parts, evaluate=False) if len(parts) > 1 else parts[0]
                # Symbolically confirm if possible
                proved = False
                try:
                    test_syms = {s: sp.Symbol(s.name, positive=True) if s in strict else sp.Symbol(s.name, nonnegative=True) for s in syms}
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

        def by_sign(bad: Any) -> Optional[Dict[str, Any]]:
            """The fewest signs that nothing states and that leave the step holding, where a failure is down to them. None where it
            fails for positive values too, or at values that a stated sign or range allows."""
            if tol is not None or not isinstance(lhs_eval, sp.Expr) or not isinstance(rhs_eval, sp.Expr):
                return None
            start, held = (bad[0], bad[2], bad[3]), []
            for _ in range(4):
                tag, extra = _under_equations([], assum_parts, lhs_eval, rhs_eval, assump_map, tol, ctx, rng, deadline,
                                              start=start, counted=counted, holding=held)
                if tag != "CONDITIONAL":
                    return None
                held = extra.pop("_held")
                if extra["conditionProved"]:
                    break
                # Not proved: tried once more at large values as well. A failure there adds the signs that it lacks.
                some, failed = sample([v for v in open_vars + signed_vars if v not in held], [])
                if failed is None and some:
                    break
                if failed is None:
                    return None
                start = (failed[0], failed[2], failed[3])
            else:
                return None
            if all(_eval_numeric(bad[0][v], {}).real >= 0 for v in held if v in bad[0]):
                return None
            # The first failure is the one to show: it is among the values that the condition leaves out.
            extra.update(point_info(bad))
            return extra

        parted: Dict[str, Any] = {}

        def in_parts(turned: bool) -> Tuple[int, Optional[Tuple[Dict[sp.Symbol, Any], List[sp.Symbol], Any, Any]]]:
            """How many points from the parts of what the conditions allow agree, and the first that doesn't."""
            if "of" not in parted:
                parted["of"] = _parts_of(list(assum_parts) + [sp.Ge(c, 1) for c in counted], own, open_vars, assump_map, rng, deadline,
                                         few=rough, sides=[lhs_eval, rhs_eval])
                parted["missed"] = parted["of"] is not None and not parted["of"].all
                parted["below"] = False
            pieces = parted["of"]
            if pieces is None:
                return 0, None
            count = 0
            until = min(deadline, time.monotonic() + (12.0 if rough else 5.0))
            plain = pieces.turned if turned else pieces.points
            for k, pt in enumerate(plain + ([] if turned or rough else pieces.far)):
                if time.monotonic() > until:
                    parted["missed"] = True
                    break
                value = _eval_numeric if k < len(plain) else _exact_value
                lv, rv, ok = both_at(pt, value)
                if ok is False and rough and tol is None and isinstance(diff, sp.Expr):
                    ok = bool(abs(lv - rv) <= mpmath.mpf("1e-9") * (_term_size(lhs_eval, pt) + _term_size(rhs_eval, pt)))
                if ok:
                    count += 1
                    parted["below"] = parted["below"] or not turned and any(_mp_eval(pt[v]) < 0 for v in own if v in pt)
                elif ok is False:
                    return count, (pt, [v for v in own if not turned and _mp_eval(pt[v]) < 0], lv, rv)
                elif not _has_no_value([lhs_eval, rhs_eval], pt):
                    parted["missed"] = True
            return count, None

        def fails_in_a_part(bad: Any) -> Dict[str, Any]:
            """The answer for a real point of some part at which the sides differ."""
            nonlocal eval_out
            found = by_sign(bad) if ok_pos + ok_parts > 0 else None
            if found is not None:
                eval_out = f"False (holds for {found['condition']})"
                return make_answer("CONDITIONAL", found)
            eval_out = "False"
            info = point_info(bad)
            if not rough:
                info.update(_diagnose_counterexample(lhs_eval, rhs_eval, bad[2], bad[3], own, vars_list, assump_map, assum_parts, rng, ctx))
            return make_answer("COUNTEREXAMPLE", info)

        # Stage 1: Positive values
        ok_parts = 0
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
                found = by_sign(bad) if ok_pos > 0 else None
                if found is not None:
                    eval_out = f"False (holds for {found['condition']})"
                    return make_answer("CONDITIONAL", found)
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
                found = by_sign(bad) if ok_pos > 0 else None
                if found is None:
                    # A condition that is not looked for in every part must not be given.
                    ok_parts, elsewhere = in_parts(False)
                    if elsewhere is not None:
                        return fails_in_a_part(elsewhere)
                blamed = [s for s in bad[1] if s in open_vars] or bad[1]
                c_info = found or cond_info(blamed, "nonneg")
                eval_out = f"False (holds for {c_info['condition']})"
                info.update(c_info)
                return make_answer("CONDITIONAL", info)

        # Real values from every part of what the conditions allow.
        ok_parts, bad = in_parts(False)
        if bad is not None:
            return fails_in_a_part(bad)

        # Stage 4: Complex values for open symbols
        ok_complex = 0
        if open_vars:
            ok_complex, bad = sample(signed_vars, open_vars)
            if bad is None:
                more, bad = in_parts(True)
                ok_complex += more
            if bad is not None:
                info = point_info(bad)
                if ok_pos + ok_signed + ok_real + ok_parts == 0:
                    eval_out = "False"
                    return make_answer("COUNTEREXAMPLE", info)
                c_info = cond_info(open_vars, "real")
                eval_out = f"False (holds for {c_info['condition']})"
                info.update(c_info)
                return make_answer("CONDITIONAL", info)

        total_ok = ok_pos + ok_signed + ok_real + ok_complex
        # Agreement shows nothing where a part was not reached, nor real values alone where nothing says that they are real.
        if parted["missed"] or total_ok == 0 and open_vars:
            total_ok = 0
        else:
            total_ok += ok_parts
        if total_ok > 0:
            only = ""
            if not parted["below"] and ((signed_vars and ok_signed == 0) or (open_vars and ok_real == 0)):
                only = "positive"
            elif open_vars and ok_complex == 0:
                only = "real"
            eval_out = "True (within tolerance)" if tol is not None else f"True (sampled at {total_ok} point{'s' if total_ok != 1 else ''})"
            return make_answer("NUMERIC_OK", {"points": total_ok, "only": only})
        eval_out = "Undecided"
        return make_answer("INCONCLUSIVE")

    def about(st: Dict[str, Any]) -> Set[str]:
        """What a step speaks of, through its definitions too."""
        names: Set[str] = set()
        for part in [st.get("left"), st.get("right"), st.get("claim")] + list(st.get("equations") or []):
            if part is not None:
                names |= _names_of(part) | _names_of(wl.substitute_ast(part, all_rules))
        return names

    def left_open(message: str, tag: str = "ERROR") -> Dict[str, Any]:
        said = {"error": message[:300]} if message else {}
        return {"tag": tag, **said, **_blank_answer()}

    def by_size(st: Dict[str, Any]) -> Optional[Dict[str, Any]]:
        """A step that stays open, tried at a few small sizes."""
        if "left" not in st or "right" not in st or st.get("equations") or st.get("tolerance") is not None or circular:
            return None
        seen = _small_sizes([wl.substitute_ast(st[k], all_rules) for k in ("left", "right")], [wl.substitute_ast(a, all_rules) for a in norm_assums],
                            ctx.running_sub_bases, rng, min(10.0, deadline - time.monotonic()))
        if seen is None:
            return None
        test, found = seen
        out = left_open("", "NUMERIC_OK")
        for side, key in (("left", "readLeft"), ("right", "readRight")):
            try:
                out[key] = ctx.format_latex(ctx.to_sympy(st[side], evaluate=False))
            except Exception:
                pass
        if "agrees" in found:
            named = [", ".join(f"{ctx.latex_names.get(n) or _ident_latex_name(n)}={v}" for n, v in zip(test.sizes, size)) for size in test.tuples]
            return {**out, "points": found["agrees"], "only": found["only"], "domainKind": "sizes", "sizesTeX": named}

        def shown(v: Any) -> str:
            return _format_mp(_mp_eval(sp.sympify(complex(v)))) if v.ndim == 0 else "a " + "×".join(map(str, v.shape)) + " matrix"

        def plain(name: str) -> str:
            return ctx.format_display(sp.Symbol(name))

        values = [(plain(n), v) for n, v in test.env.items() if not isinstance(v, np.ndarray)]
        values += [(f"{plain(k[0])}_{','.join(map(str, k[1:]))}" if k[0] in ctx.running_sub_bases else f"{plain(k[0])}({', '.join(map(str, k[1:]))})", v) for k, v in test.terms.items()]
        names = sorted(test.heads) + sorted(test.matrices)
        out.update({"tag": "NOT_FOR_ALL" if names else "COUNTEREXAMPLE", "at": ", ".join(f"{n} = {v}" for n, v in values), "leftValue": shown(found["differs"][0]),
                    "rightValue": shown(found["differs"][1])})
        if names:
            out.update({"withTeX": [], "namesTeX": [ctx.latex_names.get(n) or _ident_latex_name(n) for n in names]})
        return out

    def endless(st: Dict[str, Any]) -> Optional[Dict[str, Any]]:
        """Where the endless sums and integrals of a step have a value, written out for the answer."""
        if circular or "error" in st:
            return None
        parts = [wl.substitute_ast(p, all_rules) for p in [st[k] for k in ("left", "right", "claim") if k in st] + list(st.get("equations") or [])]
        if "Infinity" not in repr(parts):
            return None

        def judged() -> Optional[Dict[str, Any]]:
            exprs = [ctx.to_sympy(p, evaluate=False) for p in parts]
            told = _endless(exprs, assum_parts, assump_map, random.Random(3))
            if told and "condition" in told:
                conditions = told["condition"]
                told = {**told, "condition": " && ".join(ctx.format_display(c) for c in conditions), "conditionTeX": r" \text{ and } ".join(ctx.format_latex(c) for c in conditions)}
            return told
        try:
            return _with_timeout(max(0.5, min(8.0, deadline + 3 - time.monotonic())), judged)
        except Exception:
            return None

    def checked(st: Dict[str, Any], still_to_come: int = 0) -> Dict[str, Any]:
        out = checked_so_far(st, still_to_come)
        told = endless(st)
        return {**_with_endless({**out, "_endless": told}), "_endless": told} if told else out

    def checked_so_far(st: Dict[str, Any], still_to_come: int = 0) -> Dict[str, Any]:
        """One step. Whatever goes wrong in it leaves only that step open."""
        if "error" in st:
            return left_open(st["error"])
        if st.get("settled"):
            return check_one(st)
        names = about(st)
        for lost, why in lost_defs:
            if not lost or lost & names:
                return left_open(why)
        try:
            # A slow step leaves some time for each of the others.
            left = deadline - time.monotonic()
            out = _with_timeout(max(0.5, left - still_to_come * min(5.0, left / (2 * len(step_asts)))), lambda: check_one(st))
            if out is None:
                out = left_open("", "TIMEOUT")
        except wl.WLBlockedError:
            raise
        except RecursionError:
            out = left_open("The expression is nested too deeply.")
        except wl.WLIgnoredCondition as exc:
            return {**left_open(exc.args[0]), "ignoredTeX": ctx.format_latex(ctx.to_sympy(ctx.normalize_subscript_key(exc.args[1]), evaluate=False))}
        except Exception as exc:
            out = left_open(str(exc) if isinstance(exc, wl.WLParseError) else f"{type(exc).__name__}: {exc}")
        sized = by_size(st) if out.get("tag") in ("INCONCLUSIVE", "TIMEOUT", "ERROR") else None
        out = sized or out
        # An assumption that can't be used may be broken by the very values at which the step fails. At small sizes every one that could
        # be read was judged.
        missed = [u for u in unread if (u[0] is None or u[0] & names) and (not sized or u[2])]
        if out.get("tag") in _FAILING and missed:
            out = {k: v for k, v in out.items() if k not in ("at", "leftValue", "rightValue", "relation", "factor", "factorTeX")}
            out.update({"tag": "UNREAD_ASSUMPTIONS", "decided": "", "unreadTeX": [u[1] for u in missed if u[1]][:2]})
        why = next((u[2] for u in missed if u[2]), "")
        if why:
            out["error"] = why[:300]
        return out

    results = [checked(st, len(step_asts) - 1 - i) for i, st in enumerate(step_asts)]
    if results:
        try:
            standalone = _with_timeout(5.0, lambda: _build_standalone_check_script(results), "")
        except wl.WLBlockedError:
            raise
        except Exception:
            standalone = ""
        for r in results:
            r.pop("_aux_vars", None)
            r.pop("_held", None)
        results[0]["defsTeX"] = defs_tex
        results[0]["assumTeX"] = assum_tex
        results[0]["standaloneScript"] = standalone
    return results


def _stands_apart(definitions: Sequence[str], facts: Sequence[str], claim: str, premise: str, deadline: float) -> bool:
    """Whether a premise stands apart from a claim: there are values at which the definitions and facts hold, the claim is true and
    the premise is not. A premise that follows from the claim is the claim in another form, or part of it, and would prove it by
    assuming it. True only when such values are found. Each unknown function may be taken to be a constant, which is one function it
    could be, if the claim then holds whatever the other values are. Matrices and the like are not searched, so a premise about
    them never stands apart. As quodApart in check.wl.

    Values count only where every part of the claim, the premise and the facts is real and finite: a side with no value, or a
    complex one, is not a false side. A premise that takes a root or an inverse function of the quantities never stands apart,
    since it may differ from the claim in nothing but which branch is taken."""
    ctx = wl.WLContext()
    rules = [r for r in (wl.parse_rule_ast(c) for c in definitions) if r is not None]
    fact_asts = [wl.parse_wl(c) for c in facts]
    claim_ast, premise_ast = wl.parse_wl(claim), wl.parse_wl(premise)
    rules = wl.expand_indexed(rules, fact_asts, [claim_ast, premise_ast])
    ctx.register_running_subscripts([r.lhs for r in rules] + [r.rhs for r in rules] + fact_asts + [claim_ast, premise_ast])
    rules = [wl.Rule(lhs=ctx.normalize_subscript_key(r.lhs), params=r.params, rhs=ctx.normalize_subscript_key(r.rhs)) for r in rules]
    fact_asts = [ctx.normalize_subscript_key(a) for a in fact_asts]
    claim_ast, premise_ast = ctx.normalize_subscript_key(claim_ast), ctx.normalize_subscript_key(premise_ast)
    for a in fact_asts:
        if isinstance(a, wl.Call) and isinstance(a.head, wl.Sym) and a.head.name == "Equal" and len(a.args) == 2:
            lhs, rhs = a.args
            if isinstance(lhs, wl.Sym) and lhs.name not in wl.DOMAIN_NAMES and not wl._ast_contains_sym(rhs, lhs.name):
                rules.append(wl.Rule(lhs=lhs, params=(), rhs=rhs))
    if wl.rules_are_circular(rules):
        return False
    declared = _ast_declared_mat_vec_syms(fact_asts)
    asts = [wl.substitute_ast(a, rules) for a in [claim_ast, premise_ast] + fact_asts]
    if any(_ast_is_mat_or_op(a, declared) for a in asts[:2]):
        return False
    c, e = (ctx.to_sympy(a, evaluate=True) for a in asts[:2])
    # As written, before anything cancels: a b/b^2 has no value at b = 0.
    written = [ctx.to_sympy(a, evaluate=False) for a in asts[:2]]

    def branched(expr: Any) -> bool:
        if not isinstance(expr, sp.Basic):
            return False
        for node in sp.preorder_traversal(expr):
            if isinstance(node, sp.Pow) and node.base.free_symbols and node.exp.is_number and node.exp.doit().is_integer is not True:
                return True
            if isinstance(node, (sp.asin, sp.acos, sp.atan, sp.atan2, sp.acot, sp.asec, sp.acsc, sp.acosh, sp.asech, sp.LambertW, sp.arg)) and node.free_symbols:
                return True
        return False

    if branched(written[1]) or branched(e):
        return False
    given: List[Any] = []
    for a, raw in zip(asts[2:], fact_asts):
        # What can't be read may rule any value out, unless it is about other quantities.
        try:
            read = _flatten_and(ctx.to_sympy(a, evaluate=True))
        except Exception:
            names = {s.name for s in (c.free_symbols | e.free_symbols) if isinstance(s, sp.Symbol)}
            if any(wl._ast_contains_sym(raw, n) for n in names):
                return False
            continue
        given.extend(g for g in read if g is not sp.true and g is not True)
        written.append(ctx.to_sympy(a, evaluate=False))
    if c is sp.false or c is False or e is sp.true or e is True:
        return False

    def constants(expr: Any, table: Dict[Any, Any]) -> Any:
        if not isinstance(expr, sp.Basic):
            return expr
        return expr.replace(lambda n: _is_unknown_applied_func(n), lambda n: table[n.func]).doit()

    variants = [(c, e, given, written)]
    unknown = sorted({n.func for x in [c, e] + given if isinstance(x, sp.Basic) for n in x.atoms(sp.core.function.AppliedUndef) if _is_unknown_applied_func(n)}, key=str)
    if unknown:
        table = {f: sp.Rational(10 * k + 17, 10) for k, f in enumerate(unknown)}
        fixed = constants(c, table)
        # With a function fixed, the claim is about all values of its arguments, so none may be chosen to make it true.
        if isinstance(fixed, sp.Equality):
            fixed = sp.true if _with_timeout(2.0, lambda: sp.simplify(fixed.lhs - fixed.rhs)) == 0 else sp.false
        if fixed is sp.true or fixed is True:
            variants.append((sp.true, constants(e, table), [constants(g, table) for g in given], [constants(w, table) for w in written]))

    rng = random.Random(7)
    values = [sp.Integer(v) for v in (-3, -2, -1, 0, 1, 2, 3, 5)] + [sp.Rational(-7, 3), sp.Rational(-1, 2), sp.Rational(1, 2), sp.Rational(5, 4)]

    def real(expr: Any) -> Optional[Any]:
        """The number an expression is, where that is one real and finite number."""
        number = sp.N(expr.doit(), 40)
        if not number.is_number or number.has(sp.nan, sp.zoo, sp.oo, -sp.oo):
            return None
        re_part, im_part = number.as_real_imag()
        return re_part if abs(im_part) < sp.Float("1e-20") else None

    def defined(written: List[Any], point: Dict[sp.Symbol, Any]) -> bool:
        for whole in written:
            if not isinstance(whole, sp.Basic):
                continue
            for node in sp.preorder_traversal(whole):
                if isinstance(node, sp.Expr) and node.free_symbols and node.free_symbols <= set(point):
                    if real(node.xreplace(point)) is None:
                        return False
        return True

    def differ(e: Any, point: Dict[sp.Symbol, Any]) -> bool:
        if not isinstance(e, sp.Equality):
            return True
        one, two = real(e.lhs.subs(point)), real(e.rhs.subs(point))
        return one is not None and two is not None and abs(one - two) > sp.Float("1e-20") * (1 + abs(one) + abs(two))

    def witness(c: Any, e: Any, given: List[Any], written: List[Any]) -> bool:
        if not isinstance(c, (sp.Basic, bool)) or not isinstance(e, (sp.Basic, bool)):
            return False
        if any(isinstance(x, sp.Basic) and x.has(sp.Derivative, sp.Integral, sp.Sum, sp.Product, sp.Limit, sp.MatrixBase, sp.MatrixExpr) for x in (c, e)):
            return False
        wanted = _free_vars([c, e])
        # A fact about other quantities holds whatever these are.
        relevant: List[Any] = []
        while True:
            more = [g for g in given if g not in relevant and set(_free_vars([g])) & set(wanted)]
            if not more:
                break
            relevant.extend(more)
            wanted = _free_vars([c, e] + relevant)

        def holds(point: Dict[sp.Symbol, Any], claim_known: bool) -> bool:
            if any(v.is_real is not True for v in point.values()):
                return False
            if any(_eval_pred(g, point) is not True for g in relevant):
                return False
            if not claim_known and _claim_truth(c.subs(point) if isinstance(c, sp.Basic) else c, {}, exactly=True) is not True:
                return False
            # The claim and the premise are written first, then the facts, of which the relevant ones count.
            if not defined(written[:2] + [w for w in written[2:] if set(_free_vars([w])) & set(wanted)], point):
                return False
            return _claim_truth(e.subs(point) if isinstance(e, sp.Basic) else e, {}, exactly=True) is False and differ(e, point)

        # An inequality, or a claim that always holds, is met at plain points.
        for _ in range(60):
            if time.monotonic() > deadline:
                return False
            if holds({v: rng.choice(values) for v in wanted}, claim_known=False):
                return True
        # An equation is met by solving it for one of its symbols.
        if not isinstance(c, sp.Equality):
            return False
        for name in _free_vars([c]):
            try:
                solutions = _with_timeout(2.0, lambda: sp.solve(c.lhs - c.rhs, name, dict=False), default=[]) or []
            except NotImplementedError:
                continue
            others = [v for v in wanted if v != name]
            for solution in solutions[:4]:
                if not isinstance(solution, sp.Expr) or solution.has(sp.Piecewise):
                    continue
                for _ in range(12):
                    if time.monotonic() > deadline:
                        return False
                    point = {v: rng.choice(values) for v in others}
                    value = solution.subs(point)
                    if not value.is_number or value.is_real is not True:
                        continue
                    point[name] = value
                    off = _with_timeout(1.0, lambda: sp.simplify(c.lhs.subs(point) - c.rhs.subs(point)))
                    if off == 0 and holds(point, claim_known=True):
                        return True
        return False

    for variant in variants:
        if _with_timeout(min(5.0, max(0.0, deadline - time.monotonic())), lambda v=variant: witness(*v), default=False):
            return True
    return False


def _principal_values(node: Any) -> Any:
    """Integrals marked as principal values, put in as the numbers they are."""
    def turned(n: Any) -> Any:
        if _head_name(n) != "Integrate" or not any(_head_name(a) == "Rule" and a.args == (wl.Sym("PrincipalValue"), wl.Sym("True")) for a in n.args):
            return n
        refused = wl.WLParseError("Quod supports a principal value with SymPy only where it is over one variable and has no letters in it.")
        over = [a for a in n.args[1:] if isinstance(a, wl.Lst)]
        if len(over) != 1 or len(over[0].items) != 3 or examples.names(wl.Lst((n.args[0], *over[0].items))) != {getattr(over[0].items[0], "name", "")} or not isinstance(over[0].items[0], wl.Sym):
            raise refused
        ctx = wl.WLContext()
        x = sp.Dummy("x", real=True)
        body, low, high = (ctx.to_sympy(e, evaluate=True).subs(ctx.get_symbol(over[0].items[0].name), x) for e in (n.args[0], *over[0].items[1:]))
        poles = _with_timeout(4.0, lambda: sorted(r for r in sp.solveset(1 / sp.together(body), x, sp.Interval.open(low, high))), None)
        if poles is None or not all(p.is_real for p in poles) or not (low.is_finite and high.is_finite):
            raise refused
        # Around each pole, what is on its two sides is added up before it is integrated. The parts between them are as usual.
        total = mpmath.mpf(0)
        f = sp.lambdify(x, body, "mpmath")
        with mpmath.workdps(30):
            ends = [low, *poles, high]
            at = [mpmath.mpf(sp.N(e, 30)) for e in ends]
            gaps = [min(at[i] - at[i - 1], at[i + 1] - at[i]) / 3 for i in range(1, len(at) - 1)]
            for i, gap in enumerate(gaps, 1):
                near = [f(at[i] + gap / 10 ** k) + f(at[i] - gap / 10 ** k) for k in (4, 6)]
                if abs(near[1]) > 100 * (1 + abs(near[0])):
                    raise wl.WLParseError("This principal value does not exist: the integral diverges at a pole.")
                total += mpmath.quad(lambda u, i=i: f(at[i] + u) + f(at[i] - u), [gap / 10 ** 12, gap / 100, gap])
            for i in range(len(at) - 1):
                start = at[i] + (gaps[i - 1] if i else 0)
                stop = at[i + 1] - (gaps[i] if i < len(gaps) else 0)
                total += mpmath.quad(f, mpmath.linspace(start, stop, 5))
        if abs(total) < 1e-14:
            return wl.Num("0")
        return wl.Num(mpmath.nstr(total, 12, strip_zeros=False, min_fixed=-30, max_fixed=30))

    return examples.rebuilt(node, turned)


def _by_order(sides: Sequence[Any]) -> Optional[Dict[str, Any]]:
    """Sides with a remainder such as O[x]^3 are equal where their difference has no term below it."""
    if len(sides) != 2 or not any(_head_name(n) == "O" for s in sides for n in _ast_walk(s)):
        return None
    refused = {**_blank_answer(), "tag": "ERROR", "error": "", "reason": "SymPy could not expand both sides in one series, so the order of the remainder was not tested."}
    orders: List[Tuple[str, int]] = []
    around: Set[str] = set()
    ctx = wl.WLContext()

    def without(node: Any) -> Any:
        """The side without its remainder, which may only stand as a term of its own."""
        power = 1
        inner = node
        if _head_name(inner) == "Power" and _head_name(inner.args[0]) == "O" and isinstance(inner.args[1], wl.Num) and inner.args[1].raw.isdigit():
            power, inner = int(inner.args[1].raw), inner.args[0]
        if _head_name(inner) == "O" and len(inner.args) == 1:
            of = inner.args[0]
            if _head_name(of) == "Power" and isinstance(of.args[1], wl.Num) and of.args[1].raw.isdigit():
                power, of = power * int(of.args[1].raw), of.args[0]
            about = "0"
            if _head_name(of) == "Divide" and of.args[0] == wl.Num("1"):  # O[1/n], for large n.
                about, of = "large", of.args[1]
                if _head_name(of) == "Power" and isinstance(of.args[1], wl.Num) and of.args[1].raw.isdigit():
                    power, of = power * int(of.args[1].raw), of.args[0]
            elif _head_name(of) == "Plus" and len(of.args) == 2 and isinstance(of.args[0], wl.Sym) and not _names_of(of.args[1]):  # O[x - 1]
                about, of = str(-ctx.to_sympy(of.args[1], evaluate=True)), of.args[0]
            if not isinstance(of, wl.Sym):
                raise ValueError
            around.add(about)
            orders.append((of.name, power))
            return wl.Num("0")
        if _head_name(node) == "Plus":
            return wl.Call(node.head, tuple(without(a) for a in node.args))
        if any(_head_name(n) == "O" for n in _ast_walk(node)):
            raise ValueError
        return node

    try:
        plain = [without(s) for s in sides]
        if len({n for n, _ in orders}) != 1 or len(around) != 1:
            return refused
        name, order = orders[0][0], min(k for _, k in orders)
        x = ctx.get_symbol(name)
        gap = ctx.to_sympy(plain[0], evaluate=True) - ctx.to_sympy(plain[1], evaluate=True)
        if gap.atoms(sp.core.function.AppliedUndef):
            return refused
        at = next(iter(around))
        u = sp.Dummy("u", positive=True) if at == "large" else sp.Dummy("u")
        back = 1 / x if at == "large" else x - sp.sympify(at)
        gap, x = gap.subs(x, 1 / u if at == "large" else u + sp.sympify(at)), u
        # Enough terms are asked for, since a series by its first ones can lose some.
        shown = _with_timeout(8.0, lambda: sp.expand(sp.series(gap, x, 0, order + 2).removeO()), None)
        if shown is None or shown.has(sp.Integral, sp.Limit, sp.zoo, sp.nan, sp.oo):
            return refused
        low = [(sp.degree(t, x) if t.is_polynomial(x) else t.as_coeff_exponent(x)[1], t) for t in sp.Add.make_args(sp.collect(shown, x))]
        if not all(k.is_number for k, _ in ((sp.sympify(k), t) for k, t in low)):
            return refused
        kept: Dict[Any, Any] = {}
        for k, t in low:
            if t != 0 and k < order:
                kept[k] = kept.get(k, 0) + t
        left = {k: t for k, t in ((k, sp.simplify(t)) for k, t in kept.items()) if t != 0}
        if not left:
            return {**_blank_answer(), "tag": "VERIFIED"}
        first = left[min(left)]
        point = {v: sp.Rational(7 + 3 * i, 5) for i, v in enumerate(sorted(first.free_symbols, key=str))}
        if not abs(sp.N(first.subs(point), 20)) > 1e-12:
            return refused
        return {**_blank_answer(), "tag": "COUNTEREXAMPLE", "relation": "order", "at": "", "leftValue": "", "rightValue": "", "termTeX": ctx.format_latex(first.subs(x, back)), "orderTeX": ctx.format_latex(back ** order)}
    except (wl.WLParseError, ValueError, TypeError, AttributeError, NotImplementedError, sp.PolynomialError):
        return refused


_OPEN = {"INCONCLUSIVE", "TIMEOUT", "NOTHING_RANDOM", "ERROR"}


def _example_answer(found: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    """What concrete examples showed, as an answer."""
    ctx = wl.WLContext()

    def shown_name(name: str) -> str:
        name = re.sub(r"^WL_(.*)_given_\d+$", r"\1", name)
        return name[3:].replace("_", " ") if name.startswith("WL_") else ctx.format_display(sp.Symbol(name))

    def number(v: Any) -> str:
        v = complex(v)
        return f"{v.real:.6g}" if abs(v.imag) <= 1e-12 * (1 + abs(v)) else f"{v.real:.4g}{v.imag:+.4g}i"

    def shown(v: Any) -> str:
        if isinstance(v, bool):
            return str(v)
        v = v.of if isinstance(v, examples.Row) else v
        if np.ndim(v) == 0:
            return number(v)
        return "{" + ", ".join(shown(x) for x in v) + "}"

    if "layout" in found:
        return {"tag": "ERROR", "reason": "Each side is the transpose of the other. Which one is right depends on how a derivative by a vector or a matrix is laid out, and the context does not say that."}
    if "agrees" in found:
        sizes = [", ".join(f"{_ident_latex_name(n)}={v}" for n, v in size) for size in found["sizes"]]
        return {"tag": "NUMERIC_OK", "points": found["agrees"], "only": "", "domainKind": "examples", "unsettled": found["unsettled"], "sizesTeX": [s for s in sizes if s]}
    if found["unread"]:
        return {"tag": "UNREAD_ASSUMPTIONS", "unreadTeX": [_plain_tex(f) for f in found["unread"][:2]]}
    left, right = ("", "") if found["claim"] else map(shown, found["differs"])
    at = ", ".join(f"{shown_name(k)} = {shown(v)}" for k, v in list(found["at"].items())[:5] if np.size(v) <= 9)
    out = {"tag": "NOT_FOR_ALL" if found["heads"] else "COUNTEREXAMPLE", "relation": "claim" if found["claim"] else "", "at": at, "leftValue": left, "rightValue": right}
    if found["heads"]:
        out.update({"withTeX": [], "namesTeX": sorted({_ident_latex_name(re.sub(r"^WL_(.*)_given_\d+$", r"\1", n)) for n in found["heads"]})})
    return out


def _outcome_answer(found: Dict[str, Any]) -> Dict[str, Any]:
    if "differs" in found:
        left, right = ("", "") if found["claim"] else (f"{float(v):.6g}" for v in found["differs"])
        return {"tag": "COUNTEREXAMPLE", "relation": "claim" if found["claim"] else "", "at": "", "leftValue": left, "rightValue": right}
    if found["sample"]:  # That they all follow one distribution is never said by being independent.
        return {"tag": "SAMPLE", "apart": found["stated"], "namesTeX": [_ident_latex_name(n) for n in found["sample"]], "points": found["agrees"]}
    return {"tag": "NUMERIC_OK", "points": found["agrees"], "only": "", "domainKind": "averages"}


def _run_pass(p: Dict[str, Any], deadline: float) -> List[Dict[str, Any]]:
    """One answer for each step. Those that a named distribution can be written out in go apart from the others, which may speak of the same
    quantity outside an average."""
    steps = p.get("steps", [])
    if len(steps) < 2 or "Distributed" not in repr((steps, p.get("assumptions", []))):
        return _run_group(p, deadline)
    try:
        rules = [r for r in (wl.parse_rule_ast(c) for c in p.get("definitions", [])) if r is not None and not wl.says_nothing(r)]
        facts = [wl.parse_wl(a) if isinstance(a, str) else a for a in p.get("assumptions", [])]
    except wl.WLParseError:
        return _run_group(p, deadline)

    def written_out(st: Dict[str, Any]) -> bool:
        try:
            sides = [wl.parse_wl(c) if isinstance(c, str) else c for c in ([st["claim"]] if st.get("claim") else [st["left"], st["right"]])]
            return examples.with_laws([wl.substitute_ast(s, rules) for s in sides], facts) is not None
        except (wl.WLParseError, KeyError):
            return False

    apart = [i for i, st in enumerate(steps) if written_out(st)]
    if not 0 < len(apart) < len(steps):
        return _run_group(p, deadline)
    results: List[Dict[str, Any]] = [{} for _ in steps]
    listed: Dict[str, Any] = {}
    for group in (apart, [i for i in range(len(steps)) if i not in apart]):
        share = 1.0 if results[apart[0]] else len(group) / len(steps)
        got = _run_group({**p, "steps": [steps[i] for i in group]}, time.monotonic() + share * max(0.0, deadline - time.monotonic()))
        listed.update({k: got[0].pop(k) for k in ("defsTeX", "assumTeX") if k in got[0]})
        for i, answer in zip(group, got):
            results[i] = answer
    results[0].update(listed)
    return results


_CASE_PASSED = {"VERIFIED", "NUMERIC_OK", "BY_DEFINITION", "BY_ASSUMPTION", "SAME_TEXT"}
_CASE_FAILED = {"COUNTEREXAMPLE", "FALSE", "NOT_FOR_ALL", "CONDITIONAL", "HOLDS_IF", "FAILS_AT", "SAMPLE"}


def _equations_in(sides: Sequence[Any]) -> List[Tuple[Any, Any]]:
    """The equations on which a case in the step depends, as c == 3 in If[c == 3, 2, 1], or i == j in a Kronecker delta."""
    found: List[Tuple[Any, Any]] = []

    def equal(cond: Any) -> None:
        for n in _ast_walk(cond):
            if _head_name(n) in ("Equal", "Unequal", "SameQ", "UnsameQ") and len(n.args) == 2 and (n.args[0], n.args[1]) not in found:
                found.append((n.args[0], n.args[1]))

    for side in sides:
        for n in _ast_walk(side):
            h = _head_name(n)
            if h in ("If", "Boole") and n.args:
                equal(n.args[0])
            elif h == "Piecewise" and n.args and isinstance(n.args[0], wl.Lst):
                for row in n.args[0].items:
                    if isinstance(row, wl.Lst) and len(row.items) == 2:
                        equal(row.items[1])
            elif h == "Which":
                for cond in n.args[::2]:
                    equal(cond)
            elif h in ("KroneckerDelta", "DiscreteDelta"):
                pairs = [(n.args[0], b) for b in n.args[1:]] if h == "KroneckerDelta" and len(n.args) > 1 else [(a, _ZERO) for a in n.args]
                found += [q for q in pairs if q not in found]
    return found


def _case_values(a: Any, b: Any, sides: Sequence[Any], facts: Sequence[Any], random_ones: Set[str]) -> Optional[List[Tuple[str, Any, bool]]]:
    """Values of one letter with which a == b holds: its name, the value, and whether something else is said of the letter that could not
    be seen to hold with it. An empty list where the context rules them all out, or a == b holds at single points of an integral only,
    which does not change it. None where no value was found."""
    ends: Dict[str, List[Any]] = {}
    smooth: Set[str] = set()
    inner: Set[str] = set()
    for side in sides:
        for n in _ast_walk(side):
            h = _head_name(n)
            if h in ("Sum", "Product", "Table"):
                for r in n.args[1:]:
                    if isinstance(r, wl.Lst) and len(r.items) in (2, 3) and isinstance(r.items[0], wl.Sym):
                        ends[r.items[0].name] = [_ONE, r.items[1]] if len(r.items) == 2 else [r.items[1], r.items[2]]
            elif h in ("Integrate", "NIntegrate"):
                smooth |= {r.items[0].name for r in n.args[1:] if isinstance(r, wl.Lst) and isinstance(r.items[0], wl.Sym)}
            elif h == "D":
                inner |= set().union(*(_names_of(v.items[0] if isinstance(v, wl.Lst) and v.items else v) for v in n.args[1:]))
            elif h == "Limit":
                inner |= wl._bound_here(n)
    letters = _names_of(a) | _names_of(b)
    if letters & smooth:
        return []
    if letters & (random_ones | inner):
        return None
    pairs = [(a, b)]
    if letters & set(ends):
        pairs = []
        for which in (0, 1):
            x, y = a, b
            for _ in range(4):
                put = {v: e[which] for v, e in ends.items()}
                if any(wl._ast_contains_sym(e, "Infinity") for v, e in put.items() if v in _names_of(x) | _names_of(y)):
                    put = {v: _call("Plus", e[0], _ONE) for v, e in ends.items()}
                x, y = wl._replace_ast(x, put), wl._replace_ast(y, put)
            pairs.append((x, y))
    out: List[Tuple[str, Any, bool]] = []
    any_value = False
    for x, y in pairs:
        names = sorted(_names_of(x) | _names_of(y), key=lambda v: (sum(v in _names_of(f) for f in facts), v))
        heads = {n.head.name for q in (x, y) for n in _ast_walk(q) if isinstance(n, wl.Call) and isinstance(n.head, wl.Sym)}
        names = [v for v in names if v not in heads]
        if not names and not heads:
            any_value = True  # Two numbers: every test has it.
            continue
        for v in names:
            values: List[Any] = []
            if x == wl.Sym(v) and v not in _names_of(y):
                values = [y]
            elif y == wl.Sym(v) and v not in _names_of(x):
                values = [x]
            elif not heads & {"Subscript"}:
                values = _solved_for(x, y, v)
            for value in values:
                tied = False
                out_of_reach = False
                for f in facts:
                    if v in _names_of(f):
                        held = _holds_with(f, v, value)
                        out_of_reach = out_of_reach or held is False
                        tied = tied or held is None
                any_value = True
                if not out_of_reach and all((v, value) != q[:2] for q in out):
                    out.append((v, value, tied))
            if values:
                break
    return out if any_value else None


def _holds_with(fact: Any, name: str, value: Any) -> Optional[bool]:
    """Whether what is said of a letter holds with this value put in, or None where that is not seen."""
    parts = _and_parts(fact)
    if len(parts) > 1:
        seen = [_holds_with(q, name, value) for q in parts if name in _names_of(q)]
        return False if False in seen else None if None in seen else True
    if _head_name(fact) == "Element" and len(fact.args) == 2 and isinstance(fact.args[1], wl.Sym):
        said = fact.args[0].args if _head_name(fact.args[0]) == "Alternatives" else fact.args[0].items if isinstance(fact.args[0], wl.Lst) else (fact.args[0],)
        if wl.Sym(name) in said:
            try:
                got = wl.WLContext().to_sympy(value, evaluate=True)
            except Exception:
                return None
            if fact.args[1].name == "Complexes":
                return True
            if not got.is_number:
                return True if isinstance(value, wl.Sym) else None
            return {"Integers": got.is_integer, "PositiveIntegers": got.is_integer and got.is_positive, "NonNegativeIntegers": got.is_integer and got.is_nonnegative,
                    "Reals": got.is_real, "PositiveReals": got.is_positive, "NonNegativeReals": got.is_nonnegative, "Rationals": got.is_rational}.get(fact.args[1].name)
        return True
    try:
        got = wl.WLContext().to_sympy(wl._replace_ast(fact, {name: value}), evaluate=True)
        got = sp.simplify(got) if got not in (sp.true, sp.false) else got
    except Exception:
        return None
    return True if got == sp.true else False if got == sp.false else None


def _solved_for(a: Any, b: Any, name: str) -> List[Any]:
    """Up to three values of a letter with which a == b holds, solved for or found among small whole numbers."""
    ctx = wl.WLContext()
    try:
        gap = ctx.to_sympy(a, evaluate=True) - ctx.to_sympy(b, evaluate=True)
        x = ctx.to_sympy(wl.Sym(name), evaluate=True)
        if not isinstance(x, sp.Symbol) or gap.has(sp.core.function.AppliedUndef):
            return []
        if gap.free_symbols == {x} and gap.has(sp.Mod, sp.floor, sp.ceiling, sp.cos, sp.sin):
            whole = [wl.Num(str(k)) for k in range(0, 13) if sp.simplify(gap.subs(x, k)) == 0][:3]
            if whole:
                return whole
        found = _with_timeout(2.0, lambda: sp.solve(gap, x), [])
        stand = {v: sp.Symbol(f"zq{i}") for i, v in enumerate(sorted(gap.free_symbols, key=str))}
        letters = {ctx.to_sympy(wl.Sym(v), evaluate=True): wl.Sym(v) for v in _names_of(a) | _names_of(b)}
        back = {f"zq{i}": letters[v] for i, v in enumerate(sorted(gap.free_symbols, key=str))}
        return [wl._replace_ast(wl.parse_wl(sp.mathematica_code(f.subs(stand))), back) for f in found[:3] if isinstance(f, sp.Expr) and not f.has(sp.Piecewise, x)]
    except Exception:
        return []


def _try_cases(answer: Dict[str, Any], sides: Sequence[Any], facts: Sequence[Any], p: Dict[str, Any], tolerance: Any, deadline: float) -> None:
    """Random numbers never meet a condition such as c == 3. So a step that has one and only passed with random numbers is checked again
    with values that meet it, each of its equations in turn."""
    pairs = _equations_in(sides)
    if not pairs or answer.get("tag") != "NUMERIC_OK":
        return
    random_ones = {n for f in facts for w in _ast_walk(f) if _head_name(w) in ("RandomQuantity", "Independent", "Distributed") for n in _names_of(w)}
    left_open = False
    counted = {r.items[0].name for s in sides for n in _ast_walk(s) if _head_name(n) in ("Sum", "Product", "Table") for r in n.args[1:]
               if isinstance(r, wl.Lst) and len(r.items) > 1 and isinstance(r.items[0], wl.Sym)}
    whole = {n for f in facts for w in _ast_walk(f) if _head_name(w) == "Element" and w.args[1] in (wl.Sym("Integers"), wl.Sym("PositiveIntegers"), wl.Sym("NonNegativeIntegers"))
             for n in _names_of(w.args[0])}
    for a, b in pairs[:8]:
        letters = _names_of(a) | _names_of(b)
        # Where the sizes were tried one by one, a counter took every value in its range, and in examples places are made to coincide in
        # some rounds. A letter that a counter is compared with is one of its values there. A number such as 50 may be past what was tried.
        met = ((answer.get("domainKind") in ("sizes", "terms") and bool(letters & counted) or answer.get("domainKind") == "examples") and (letters <= counted | whole or bool(letters & counted) and isinstance(a, wl.Sym) and isinstance(b, wl.Sym))
               and not any(isinstance(n, wl.Num) and n.raw not in ("0", "1", "2") for q in (a, b) for n in _ast_walk(q)))
        values = _case_values(a, b, sides, facts, random_ones)
        if values is None:
            left_open = left_open or not met
            continue
        for name, value, tied in values:
            if time.monotonic() > deadline - 1:
                left_open = True
                break
            mine = [wl._replace_ast(s, {name: value}) for s in sides]
            step = {**({"claim": mine[0]} if len(mine) == 1 else {"left": mine[0], "right": mine[1]}), "tolerance": tolerance}
            got = _run_group({**p, "steps": [step]}, min(deadline, time.monotonic() + 8))[0]
            if got.get("tag") in _CASE_PASSED:
                continue
            if got.get("tag") not in _CASE_FAILED or tied:
                left_open = left_open or not met
                continue
            ctx = wl.WLContext()
            apart = (wl.Sym(name), value) if letters & counted else (a, b)
            texts, latex = zip(*((ctx.format_display(q), ctx.format_latex(q)) for q in (ctx.to_sympy(side, evaluate=True) for side in apart)))
            for k in ("domainKind", "points", "only", "sizes", "sizesTeX", "relation", "factor", "factorTeX"):
                answer.pop(k, None)
            answer.update({"tag": "CONDITIONAL", "condition": " != ".join(texts), "conditionTeX": r" \neq ".join(latex), "conditionProved": False,
                           "at": ", ".join(t for t in (f"{_ident_display_name(name)} = {ctx.format_display(ctx.to_sympy(value, evaluate=True))}", got.get("at", "")) if t),
                           "leftValue": got.get("leftValue", ""), "rightValue": got.get("rightValue", "")})
            return
    if left_open or len(pairs) > 8:
        for k in ("domainKind", "points", "only", "sizes", "sizesTeX"):
            answer.pop(k, None)
        answer.update({"tag": "INCONCLUSIVE", "reason": "The two sides agree at random values, but a case in this step applies only where an equation holds, and Quod could not test it there."})


def _run_group(p: Dict[str, Any], deadline: float) -> List[Dict[str, Any]]:
    definitions, assumptions, steps = p.get("definitions", []), p.get("assumptions", []), p.get("steps", [])
    early = deadline - 0.2 * max(0.0, deadline - time.monotonic())

    def read(code: Any) -> Any:
        try:
            return wl.parse_wl(code) if isinstance(code, str) else code
        except wl.WLParseError:
            return None

    rules: List[wl.Rule] = []
    lost = False
    for c in definitions:
        try:
            rule = wl.parse_rule_ast(c)
            if rule is not None and not wl.says_nothing(rule):
                rules.append(rule)
        except wl.WLParseError:
            lost = True
    lost = lost or any(rule.index for rule in rules) or wl.rules_are_circular(rules)
    facts = [read(a) for a in assumptions]
    asked: List[Optional[List[Any]]] = []
    for st in steps:
        claim = read(st["claim"]) if st.get("claim") else None
        sides = list(claim.args) if _head_name(claim) == "Equal" and len(claim.args) == 2 else [claim] if st.get("claim") else [read(st.get("left") or ""), read(st.get("right") or "")]
        asked.append(None if lost or None in sides or None in facts or st.get("equations") or st.get("tolerance") is not None else sides)
    # Steps written anew first: averages over a named distribution, derivatives of a function that is given, and principal values.
    anew, replaced, refused = list(steps), {}, {}  # type: List[Dict[str, Any]], Dict[int, Any], Dict[int, str]
    ready = [i for i, a in enumerate(asked) if a is not None]
    if len(ready) == len(steps):
        plain = [s for a in asked for s in a or []]
        known = [f for f in facts if f is not None]
        put = [wl.substitute_ast(s, rules) for s in plain] if any(_ast_has_head(s, {"Distributed"}) for s in plain + known) else plain
        law = examples.with_laws(put, known)
        if law is not None:
            put, replaced = law
        else:
            put = examples.with_slopes(plain, rules)
            motions, used = examples.solutions(put, known, rules)
            replaced = {i: wl.Sym("True") for i in used}
            put = [wl.substitute_ast(s, motions) for s in put] if motions else put
        place = 0
        for i, sides in enumerate(asked):
            mine = put[place:place + len(sides or [])]
            place += len(mine)
            try:
                mine = [_principal_values(m) for m in mine]
            except wl.WLParseError as exc:
                refused[i] = str(exc)
            except Exception:
                refused[i] = "Quod could not work out this principal value with SymPy."
            if mine != sides:
                asked[i] = mine
                numeric = any(_ast_has_head(m, {"Integrate"}) and "PrincipalValue" in repr(m) for m in sides or [])
                anew[i] = {**({"claim": mine[0]} if len(mine) == 1 else {"left": mine[0], "right": mine[1]}), "tolerance": 1e-9 if numeric else None}
    given_now = [_said for i, f in enumerate(facts) if f is not None for _said in [replaced.get(i, f)]]
    settled = _with_averages(definitions, assumptions, anew, early) if not replaced else {}
    if not settled:
        settled = _in_components(definitions, assumptions, anew, early) or _in_motion(definitions, assumptions, anew, early) if anew == list(steps) else {}
    settled = dict(settled or {})
    put_in = [wl.substitute_ast(f, rules) for f in given_now] if not lost else []
    rng = random.Random(7)
    for i, sides in enumerate(asked):
        if i in refused:
            settled[i] = {**_blank_answer(), "tag": "ERROR", "error": refused[i], "reason": refused[i]}
        elif sides is not None:
            order = _by_order([wl.substitute_ast(s, rules) for s in sides])
            if order is not None:
                settled[i] = order
            elif settled.get(i, {}).get("tag") in _OPEN and time.monotonic() < deadline - 2:
                found = examples.outcomes([wl.substitute_ast(s, rules) for s in sides], put_in, rng, 5.0)
                if found is not None:
                    settled[i] = {**settled[i], "error": "", "reason": "", **_outcome_answer(found)}
    results = _run_single_pass(definitions, assumptions, anew, deadline - min(8.0, 0.2 * max(0.0, deadline - time.monotonic())), settled, replaced)
    for i, (answer, sides) in enumerate(zip(results, asked)):
        if anew[i] is not steps[i]:
            _as_written(answer, steps[i])
        if sides is None or i in refused or answer.get("tag") not in _OPEN | {"UNREAD_ASSUMPTIONS", "NOT_FOR_ALL"} or answer.get("reason") and answer["tag"] != "ERROR":
            continue
        whole = [wl.substitute_ast(s, rules) for s in sides]
        found = examples.tried(whole, put_in, rng, min(8.0, deadline - time.monotonic())) if time.monotonic() < deadline - 1 else None
        said = _example_answer(found) if found is not None else None
        # What was seen to fail for some functions stays so, unless the examples say more.
        if said is not None and not (answer["tag"] == "NOT_FOR_ALL" and said["tag"] != "NUMERIC_OK") and not (answer["tag"] == "UNREAD_ASSUMPTIONS" and said["tag"] == "ERROR"):
            for k in ("error", "reason", "unreadTeX", "namesTeX", "withTeX", "factor", "factorTeX", "relation", "at", "leftValue", "rightValue"):
                answer.pop(k, None)
            answer.update(said)
        elif answer["tag"] == "INCONCLUSIVE" and not answer.get("at"):
            answer["reason"] = examples.unsupported(whole)
    for answer, sides, st in zip(results, asked, steps):
        if answer.get("tag") == "NUMERIC_OK":
            if sides is None:
                sides = [read(st["claim"])] if st.get("claim") else [read(st.get("left") or ""), read(st.get("right") or "")]
            if None not in sides:
                _try_cases(answer, [wl.substitute_ast(s, rules) for s in sides] if not wl.rules_are_circular(rules) else sides,
                           [f for f in facts if f is not None], {"definitions": definitions, "assumptions": assumptions}, st.get("tolerance"), deadline)
    # What was tried since then may have passed at values where a sum does have a value.
    return [_with_endless(answer) for answer in results]


def _as_written(answer: Dict[str, Any], st: Dict[str, Any]) -> None:
    """A step that was written anew is shown as it was."""
    ctx = wl.WLContext()
    sides = [wl.parse_wl(st["claim"])] if st.get("claim") else [wl.parse_wl(st["left"]), wl.parse_wl(st["right"])]
    if len(sides) == 1 and _head_name(sides[0]) == "Equal" and len(sides[0].args) == 2:
        sides = list(sides[0].args)
    for key, side in zip(("readLeft", "readRight"), sides):
        try:
            answer[key] = ctx.format_latex(ctx.to_sympy(ctx.normalize_subscript_key(side), evaluate=False))
        except Exception:
            answer[key] = _plain_tex(side)


def run_check(payload: Dict[str, Any], time_limit: int = 90) -> Any:
    deadline = time.monotonic() + max(5.0, float(time_limit) - 5.0)
    if "passes" in payload:
        out = []
        for n, p in enumerate(payload["passes"]):
            # A premise that only the selection states is tried only where it stands apart from the claim.
            apart = p.get("apart")
            if apart:
                try:
                    apart_from_claim = time.monotonic() < deadline - 5 and _stands_apart(
                        apart["definitions"], apart["facts"], apart["claim"], apart["premise"], deadline - 3)
                except Exception:
                    apart_from_claim = False
                if not apart_from_claim:
                    out.append([{"tag": "NOT_APART"}])
                    continue
            # The passes after this one get their time too.
            left = max(0.0, deadline - time.monotonic())
            share = 1.0 if n == len(payload["passes"]) - 1 else 0.6
            out.append(_run_pass(p, time.monotonic() + left * share))
        return out
    return _run_pass(payload, deadline)
