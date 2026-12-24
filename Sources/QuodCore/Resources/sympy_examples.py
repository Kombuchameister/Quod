"""Steps that SymPy cannot take as formulas, tried in concrete examples, as quodWorlds and quodOutcomes do in check.wl.

Two kinds of example are made. For matrices, vectors, gradients, sums without an end, limits, maxima and terms known only by name, every
name gets a value that meets what is stated. For averages of averages and of samples, what is random gets a few outcomes with random
chances. Agreement in all examples is never called a proof. A difference counts only where everything stated was seen to hold.
"""
from __future__ import annotations

import cmath
import itertools
import math
import random
import re
import time
from fractions import Fraction
from typing import Any, Dict, Iterable, List, Optional, Sequence, Set, Tuple

import sympy as sp

import wl_to_sympy as wl

try:
    import numpy as np
except Exception:  # NumPy is optional. Without it these steps stay open.
    np = None  # type: ignore

AVERAGES = {"Expectation", "Variance", "Covariance", "Probability", "StandardDeviation"}
RELATIONS = {"Equal", "Unequal", "Less", "LessEqual", "Greater", "GreaterEqual"}
_NUMBERS = {"Pi": math.pi, "E": math.e, "I": 1j, "True": True, "False": False}
_EXTREMA = {"MaxValue", "MinValue", "ArgMax", "ArgMin"}
# Heads that are Wolfram's own and no names of the paper.
_OWN = _EXTREMA | AVERAGES | RELATIONS | {"Grad", "D", "PauliMatrix", "MatrixExp", "MatrixPower", "KroneckerProduct", "IdentityMatrix", "DiagonalMatrix", "Conditioned", "Distributed", "RandomQuantity",
    "Independent", "PrincipalValue", "Rule", "Apply", "Thread", "Transpose", "ConjugateTranspose", "Norm", "Dot", "Tr", "Det", "Inverse", "Total", "Part", "Limit", "Sum", "Product", "Table", "Integrate",
    "Element", "Vectors", "Matrices", "Alternatives", "Subscript", "Derivative", "Function", "O", "Infinity", "KroneckerDelta", "Boole", "If", "Piecewise", "Div", "Curl", "Laplacian"}


class NoExample(Exception):
    """No concrete example can be made of the step."""


class Unsettled(Exception):
    """A sum or a limit did not settle on a value in this example."""


def head(node: Any) -> str:
    return node.head.name if isinstance(node, wl.Call) and isinstance(node.head, wl.Sym) else ""


def walk(node: Any) -> Iterable[Any]:
    yield node
    for part in wl._parts_of(node):
        yield from walk(part)


def names(node: Any) -> Set[str]:
    """The paper's names in an expression."""
    if isinstance(node, wl.Sym):
        return set() if node.name in wl.DOMAIN_NAMES or node.name in wl.BUILTIN_FUNCS or node.name in _NUMBERS or node.name in _OWN or re.fullmatch(r"[A-Z][A-Za-z]*(MatrixQ|Distribution)", node.name) else {node.name}
    if isinstance(node, wl.Call):
        return names(node.head).union(*(names(a) for a in node.args))
    if isinstance(node, wl.Lst):
        return set().union(*(names(a) for a in node.items))
    return set()


def parts(node: Any) -> List[Any]:
    if head(node) == "And":
        return [p for a in node.args for p in parts(a)]
    if head(node) == "Apply" and len(node.args) == 2 and node.args[0] == wl.Sym("And") and head(node.args[1]) == "Thread":
        return parts(node.args[1].args[0])
    if head(node) == "Element" and isinstance(node.args[0], wl.Lst):
        return [wl.Call(node.head, (x, node.args[1])) for x in node.args[0].items]
    if head(node) == "Element" and head(node.args[0]) == "Alternatives":
        return [p for x in node.args[0].args for p in parts(wl.Call(node.head, (x, node.args[1])))]
    return [node]


def call(name: str, *args: Any) -> Any:
    return wl.Call(wl.Sym(name), tuple(args))


def rebuilt(node: Any, change: Any) -> Any:
    """The expression with `change` applied to every part, from the inside out."""
    if isinstance(node, wl.Call):
        node = wl.Call(rebuilt(node.head, change), tuple(rebuilt(a, change) for a in node.args))
    elif isinstance(node, wl.Lst):
        node = wl.Lst(tuple(rebuilt(a, change) for a in node.items))
    return change(node)


def named_part(node: Any) -> Any:
    """v with the index "prime" or 1 is a name of its own."""
    if head(node) == "Subscript" and isinstance(node.args[0], wl.Sym) and all(isinstance(a, (wl.Str, wl.Num)) for a in node.args[1:]):
        return wl.Sym("WL_" + node.args[0].name + "_" + "_".join(str(getattr(a, "value", getattr(a, "raw", ""))) for a in node.args[1:]))
    # p[A | B] is another function than p[A].
    if isinstance(node, wl.Call) and isinstance(node.head, wl.Sym) and names(node.head) and any(head(a) == "Conditioned" for a in node.args):
        return wl.Call(wl.Sym(f"WL_{node.head.name}_given_{len(node.args)}"), tuple(b for a in node.args for b in (a.args if head(a) == "Conditioned" else (a,))))
    return node


class Row:
    """A vector that was transposed. It multiplies from the left, and from the right it makes a matrix."""

    def __init__(self, of: Any):
        self.of = of


class Example:
    """The step at one set of values, and how they are drawn."""

    FUNCTIONS: Dict[str, Any] = {"Exp": cmath.exp, "Sin": cmath.sin, "Cos": cmath.cos, "Tan": cmath.tan, "Sinh": cmath.sinh, "Cosh": cmath.cosh, "Tanh": cmath.tanh,
                                 "Sqrt": cmath.sqrt, "Log": cmath.log, "ArcTan": cmath.atan}
    KINDS = {"matrix": ("any", "rows", "positive", "small", "hermitian", "symmetric", "pd", "unitary", "diagonal", "antihermitian", "antisymmetric", "state", "projector"),
             "vector": ("any", "positive", "unit", "parts"), "scalar": ("real", "part", "positive", "negative", "minus", "integer", "above")}

    def __init__(self, sides: Sequence[Any], facts: Sequence[Any], rng: random.Random, seconds: float):
        if np is None:
            raise NoExample
        self.rng, self.until = rng, time.monotonic() + seconds
        self.sides = [rebuilt(s, named_part) for s in sides]
        self.facts = [p for f in facts for p in parts(rebuilt(f, named_part))]
        whole = wl.Lst(tuple(self.sides))
        self.claim = len(self.sides) == 1
        heads = {head(n) for n in walk(whole)}
        if heads & (AVERAGES | {"Integrate", "Conditioned", "Distributed", "Series", "Product", "Table", "O"}):
            raise NoExample
        self.bound = {i.items[0].name for n in walk(whole) if head(n) == "Sum" for i in n.args[1:] if isinstance(i, wl.Lst) and len(i.items) > 1 and isinstance(i.items[0], wl.Sym)}
        self.bound |= {n.args[1].args[0].name for n in walk(whole) if head(n) == "Limit" and head(n.args[1]) == "Rule" and isinstance(n.args[1].args[0], wl.Sym)}
        self.bound |= {n.args[1].name for n in walk(whole) if head(n) in _EXTREMA and len(n.args) == 2 and isinstance(n.args[1], wl.Sym)}
        self.objects: Dict[str, Tuple[str, Tuple[Any, ...], bool]] = {}
        for f in self.facts:
            if head(f) == "Element" and head(f.args[1]) in ("Vectors", "Matrices") and isinstance(f.args[0], wl.Sym):
                spec = f.args[1].args
                dims = spec[0].items if isinstance(spec[0], wl.Lst) else (spec[0],)
                if head(f.args[1]) == "Matrices" and len(dims) != 2 or len(spec) > 2:
                    raise NoExample
                self.objects[f.args[0].name] = ("matrix" if len(dims) == 2 else "vector", tuple(dims), len(spec) == 2 and spec[1] == wl.Sym("Reals"))
        self.unstated = {f.args[0].name for f in self.facts if head(f) == "Element" and head(f.args[1]) in ("Vectors", "Matrices") and len(f.args[1].args) < 2 and isinstance(f.args[0], wl.Sym)}
        # Terms and functions known only by name: r[t + k + 1], p[A, B].
        self.terms = {n.head.name for n in walk(whole) if isinstance(n, wl.Call) and isinstance(n.head, wl.Sym) and names(n.head)}
        if any(isinstance(n, wl.Call) and not isinstance(n.head, wl.Sym) for n in walk(whole)) or self.terms & set(self.objects):
            raise NoExample
        self.endless = any(head(n) == "Sum" and any(isinstance(i, wl.Lst) and i.items[-1] == wl.Sym("Infinity") for i in n.args[1:]) for n in walk(whole))
        fitting = bool(self.objects) and bool(names(whole) & set(self.objects)) or bool(heads & (_EXTREMA | {"PauliMatrix", "MatrixExp"})) or self.terms and (self.endless or "D" in heads or any(head(f) == "Equal" and any(head(a) in self.terms for a in f.args) for f in self.facts))
        if not fitting:
            raise NoExample
        about = names(whole)
        self.linked: List[Any] = []
        grown = True
        while grown:  # What bears on the step through a chain of facts counts too.
            grown = False
            for f in self.facts:
                if f not in self.linked and names(f) & about and not (head(f) == "Element" and head(f.args[1]) in ("Vectors", "Matrices")):
                    self.linked.append(f)
                    about, grown = about | names(f), True
        sizes = {x for _, dims, _ in self.objects.values() for d in dims for x in names(d)}
        ends = {x for n in walk(whole) if head(n) == "Sum" for i in n.args[1:] if isinstance(i, wl.Lst) for e in i.items[1:] for x in names(e)}
        ends |= {x for n in walk(whole) if head(n) == "IdentityMatrix" for x in names(n)}
        self.sizes = sorted((sizes | ends) - self.bound)
        used = {x for name, (_, dims, _) in self.objects.items() if name in about for d in dims for x in names(d)} | (about & set(self.sizes))
        self.sizes = [s for s in self.sizes if s in used]
        self.objects = {k: v for k, v in self.objects.items() if k in about}
        # A number that a term is taken at, as t in r[t], is a place, so it is whole.
        self.places = {x for n in walk(whole) if isinstance(n, wl.Call) and isinstance(n.head, wl.Sym) and (n.head.name in self.terms or n.head.name == "KroneckerDelta") for a in n.args for x in names(a)}
        if any(head(n) in ("If", "Boole", "Piecewise") and any(head(m) in ("Equal", "Unequal") and names(m) - self.bound for m in walk(n)) for n in walk(whole)):
            raise NoExample  # Numbers drawn at random are never equal, so they would only show one of the cases.
        self.scalars = sorted(about - set(self.objects) - set(self.sizes) - self.bound - self.terms)
        if len(self.sizes) > 3 or len(self.scalars) + len(self.objects) > 14:
            raise NoExample
        self.free = {s for s in self.scalars if not any(names(f) == {s} for f in self.linked)}
        self.env: Dict[str, Any] = {}
        self.table: Dict[Any, Any] = {}
        self.slopes = any(head(n) in ("Grad", "D") for n in walk(whole))
        self.layout = False
        self.open_sign = "either"
        self.steady, self.alike, self.tail = False, [], {}

    # Values of expressions

    def value(self, node: Any, env: Dict[str, Any]) -> Any:
        if time.monotonic() > self.until:
            raise NoExample
        if isinstance(node, wl.Num):
            return int(node.raw) if node.raw.lstrip("-").isdigit() else float(node.raw.replace("*^", "e"))
        if isinstance(node, wl.Sym):
            for place in (env, self.env, _NUMBERS):
                if node.name in place:
                    return place[node.name]
            raise NoExample
        if isinstance(node, wl.Lst):
            return np.array([self.value(x, env) for x in node.items])
        if not isinstance(node, wl.Call) or not isinstance(node.head, wl.Sym):
            raise NoExample
        h, args = node.head.name, node.args
        if h in self.terms:
            key = (h,) + tuple(self.value(a, env) for a in args)
            if any(isinstance(k, (np.ndarray, Row)) for k in key):
                raise NoExample
            if key not in self.table:
                # The terms of a sum without an end are all the same from some place on, so that it can have a value.
                self.table[key] = self.tail.setdefault(key[0], self.number("real") if self.steady else 0.0) if self.endless and max(k.real for k in key[1:]) > 9 else self.number("real" if self.open_sign == "either" else "positive")
            return self.table[key]
        if h == "Sum":
            return self.added(args[0], args[1:], env)
        if h == "Limit":
            target = args[1]
            if head(target) != "Rule" or target.args[1] != wl.Sym("Infinity") or not isinstance(target.args[0], wl.Sym):
                raise NoExample
            seen = [self.value(args[0], {**env, target.args[0].name: k}) for k in (60, 121, 243, 488)]
            if not all(self.near(s, seen[2], 1e-9) for s in seen):
                raise Unsettled
            return seen[2]
        if h in ("Grad", "D"):
            return self.slope(args, env)
        if h in _EXTREMA:
            return self.extremum(h, args, env)
        if h == "If" and len(args) == 3:
            return self.value(args[1 if self.value(args[0], env) is True else 2], env)
        return self.work(h, [self.value(a, env) for a in args])

    def added(self, body: Any, ranges: Sequence[Any], env: Dict[str, Any]) -> Any:
        if not ranges:
            return self.value(body, env)
        first = ranges[0]
        if not isinstance(first, wl.Lst) or not 2 <= len(first.items) <= 3 or not isinstance(first.items[0], wl.Sym):
            raise NoExample
        name, low = first.items[0].name, self.value(first.items[1], env) if len(first.items) == 3 else 1
        to = first.items[-1]
        if not isinstance(low, int):
            raise NoExample
        total: Any = None
        if to != wl.Sym("Infinity"):
            high = self.value(to, env)
            if not isinstance(high, int) or high - low > 2000:
                raise NoExample
            for k in range(low, high + 1):
                term = self.added(body, ranges[1:], {**env, name: k})
                total = term if total is None else self.plus([total, term])
            return 0 if total is None else total
        small = 0
        for k in range(low, low + 900):
            term = self.added(body, ranges[1:], {**env, name: k})
            size, whole = self.size(term), self.size(total) if total is not None else 0.0
            if not math.isfinite(size) or size > 1e8:
                raise Unsettled
            total = term if total is None else self.plus([total, term])
            small = small + 1 if size <= 1e-15 * max(1.0, whole) else 0
            if small >= 12 and k >= low + 40:
                return total
        raise Unsettled

    @staticmethod
    def size(x: Any) -> float:
        x = x.of if isinstance(x, Row) else x
        return float(np.max(np.abs(np.asarray(x, dtype=complex)))) if np.size(x) else 0.0

    def near(self, a: Any, b: Any, within: float) -> bool:
        if isinstance(a, Row) != isinstance(b, Row):
            return False
        a, b = (np.asarray(x.of if isinstance(x, Row) else x, dtype=complex) for x in (a, b))
        return a.shape == b.shape and bool(np.max(np.abs(a - b)) <= within * max(1e-6, np.max(np.abs(a)), np.max(np.abs(b))))

    def plus(self, x: Sequence[Any]) -> Any:
        """Terms of one shape. A plain zero goes with any."""
        x = [v for v in x if not (isinstance(v, (int, float, complex)) and v == 0)] or [0]
        shapes = {(isinstance(v, Row), np.shape(v.of if isinstance(v, Row) else v)) for v in x}
        if len(shapes) != 1:
            raise NoExample
        if isinstance(x[0], Row):
            return Row(sum((v.of for v in x[1:]), x[0].of))
        return sum(x[1:], x[0])

    def work(self, h: str, x: List[Any]) -> Any:
        def listed(v: Any) -> bool:
            return isinstance(v, (np.ndarray, Row))

        def matrix(v: Any) -> bool:
            return isinstance(v, np.ndarray) and v.ndim == 2

        if any(isinstance(v, sp.Basic) for v in x):
            return self.formal(h, x)
        if h == "Plus":
            return self.plus(x)
        if h == "Times":
            if sum(listed(v) for v in x) > 1:
                raise NoExample  # Wolfram multiplies these entry by entry, which is hardly meant.
            total: Any = 1
            for v in x:
                total = Row(total * v.of) if isinstance(v, Row) else Row(total.of * v) if isinstance(total, Row) else total * v
            return total
        if h == "Divide" and not listed(x[1]):
            if x[1] == 0:
                raise Unsettled
            return Row(x[0].of / x[1]) if isinstance(x[0], Row) else x[0] / x[1]
        if h == "Dot":
            total = x[0]
            for v in x[1:]:
                if not listed(total) or not listed(v):
                    raise NoExample
                if isinstance(v, Row):
                    if isinstance(total, Row) or total.ndim != 1:
                        raise NoExample
                    total = np.outer(total, v.of)
                    continue
                left = total.of if isinstance(total, Row) else total
                if left.shape[-1] != v.shape[0]:
                    raise NoExample
                made = left @ v
                total = Row(made) if isinstance(total, Row) and made.ndim == 1 else made if made.ndim else complex(made)
            return total
        if h in ("Transpose", "ConjugateTranspose") and len(x) == 1 and isinstance(x[0], np.ndarray):
            turned = x[0].conj() if h == "ConjugateTranspose" else x[0]
            return Row(turned) if turned.ndim == 1 else turned.T
        if h in ("Conjugate", "Re", "Im") and len(x) == 1 and not isinstance(x[0], Row):
            return {"Conjugate": np.conj, "Re": np.real, "Im": np.imag}[h](x[0]) if listed(x[0]) else {"Conjugate": complex(x[0]).conjugate(), "Re": complex(x[0]).real, "Im": complex(x[0]).imag}[h]
        if h == "Norm" and len(x) == 1 and isinstance(x[0], np.ndarray):
            return float(np.linalg.norm(x[0], 2))
        if h == "Norm" and len(x) == 2 and isinstance(x[0], np.ndarray) and (x[1] == 2 and x[0].ndim == 1):
            return float(np.linalg.norm(x[0]))
        if h in ("Tr", "Det", "Inverse", "MatrixExp") and len(x) == 1 and matrix(x[0]) and x[0].shape[0] == x[0].shape[1]:
            if h == "Tr":
                return complex(np.trace(x[0]))
            if h == "Det":
                return complex(np.linalg.det(x[0]))
            if h == "Inverse":
                if np.linalg.cond(x[0]) > 1e5:
                    raise Unsettled
                return np.linalg.inv(x[0])
            return self.exponential(x[0])
        if h == "MatrixPower" and len(x) == 2 and matrix(x[0]) and isinstance(x[1], int) and x[1] >= 0:
            return np.linalg.matrix_power(np.asarray(x[0], dtype=complex), x[1])
        if h == "IdentityMatrix" and len(x) == 1 and isinstance(x[0], int) and 0 < x[0] < 65:
            return np.eye(x[0])
        if h == "PauliMatrix" and len(x) == 1 and x[0] in (0, 1, 2, 3):
            return np.array([[[1, 0], [0, 1]], [[0, 1], [1, 0]], [[0, -1j], [1j, 0]], [[1, 0], [0, -1]]][x[0]], dtype=complex)
        if h == "KroneckerProduct" and len(x) > 1 and all(isinstance(v, np.ndarray) for v in x):
            if all(v.ndim == 1 for v in x) and len(x) == 2:
                return np.outer(x[0], x[1])
            if not all(v.ndim == 2 for v in x):
                raise NoExample
            total = x[0]
            for v in x[1:]:
                total = np.kron(total, v)
            return total
        if h == "DiagonalMatrix" and isinstance(x[0], np.ndarray) and x[0].ndim == 1:
            return np.diag(x[0])
        if h == "Total" and len(x) == 1 and isinstance(x[0], np.ndarray) and x[0].ndim == 1:
            return complex(np.sum(x[0]))
        if h == "Part" and isinstance(x[0], np.ndarray) and all(isinstance(k, int) and 1 <= k <= n for k, n in zip(x[1:], x[0].shape)) and len(x) - 1 == x[0].ndim:
            return complex(x[0][tuple(k - 1 for k in x[1:])])
        if h == "KroneckerDelta" and len(x) == 2:
            return int(x[0] == x[1])
        if h == "Abs" and not listed(x[0]):
            return abs(x[0])
        if any(listed(v) for v in x):
            raise NoExample
        if h == "Power":
            if x[0] == 0 and not complex(x[1]).real > 0:
                raise Unsettled
            if isinstance(x[1], int) and not isinstance(x[0], complex) and x[1] >= 0:
                return x[0] ** x[1]
            return complex(x[0]) ** x[1] if x[0] != 0 else 0
        if h == "Log" and len(x) == 2:
            return cmath.log(x[1]) / cmath.log(x[0])
        if h in self.FUNCTIONS and len(x) == 1:
            if h == "Log" and x[0] == 0:
                raise Unsettled
            return self.FUNCTIONS[h](x[0])
        raise NoExample

    @staticmethod
    def exponential(m: Any) -> Any:
        m = np.asarray(m, dtype=complex)
        halvings = max(0, int(math.ceil(math.log2(max(1e-9, float(np.linalg.norm(m, 1)))))) + 3)
        small, term, total = m / 2 ** halvings, np.eye(len(m), dtype=complex), np.eye(len(m), dtype=complex)
        for k in range(1, 20):
            term = term @ small / k
            total = total + term
        for _ in range(halvings):
            total = total @ total
        return total

    @staticmethod
    def formal(h: str, x: List[Any]) -> Any:
        """A function of the variable that a maximum is taken over."""
        x = [sp.nsimplify(v, rational=True) if not isinstance(v, sp.Basic) else v for v in x]
        made = {"Plus": lambda: sp.Add(*x), "Times": lambda: sp.Mul(*x), "Divide": lambda: x[0] / x[1], "Power": lambda: x[0] ** x[1], "Exp": lambda: sp.exp(x[0]), "Log": lambda: sp.log(x[0]),
                "Sin": lambda: sp.sin(x[0]), "Cos": lambda: sp.cos(x[0]), "Sqrt": lambda: sp.sqrt(x[0])}.get(h)
        if made is None:
            raise NoExample
        return made()

    def extremum(self, h: str, args: Sequence[Any], env: Dict[str, Any]) -> Any:
        """The greatest value of a polynomial, or of the exponential of one, over all real numbers, and where it is taken."""
        if len(args) != 2 or not isinstance(args[1], wl.Sym):
            raise NoExample
        x = sp.Dummy("x", real=True)
        f = self.value(args[0], {**env, args[1].name: x})
        if not isinstance(f, sp.Basic) or f.free_symbols != {x}:
            raise NoExample
        inner = f
        if isinstance(f, sp.exp):
            inner = f.args[0]
        if not inner.is_polynomial(x):
            raise NoExample
        body = sp.Poly(inner, x)
        sign = 1 if h in ("MaxValue", "ArgMax") else -1
        if body.degree() % 2 or not (sign * body.LC()).is_negative:
            raise NoExample  # It has no greatest value here, so the step does not hold for all that is allowed.
        spots = [r for r in sp.Poly(body.diff(x), x).nroots(n=30) if abs(sp.im(r)) < 1e-20]
        values = [(sign * body.as_expr().subs(x, sp.re(r)).evalf(30), sp.re(r)) for r in spots]
        top = max(v for v, _ in values)
        where = {round(float(r), 9) for v, r in values if abs(v - top) <= 1e-15 * (1 + abs(top))}
        if h in ("ArgMax", "ArgMin"):
            if len(where) != 1:
                raise NoExample  # Several places share it, and the paper may name another of them.
            return float(next(r for v, r in values if v == top))
        return float(sp.exp(sign * top)) if inner is not f else float(sign * top)

    def slope(self, args: Sequence[Any], env: Dict[str, Any]) -> Any:
        """The derivative by a number, a vector, a matrix or a term, entry by entry, from differences of the values on both sides."""
        if len(args) != 2:
            raise NoExample
        by = args[1].items[0] if isinstance(args[1], wl.Lst) and len(args[1].items) == 1 else args[1]
        if isinstance(by, wl.Sym) and by.name in self.env and by.name not in env and by.name not in self.sizes:
            store, key = self.env, by.name
        elif isinstance(by, wl.Call) and head(by) in self.terms:
            if any(names(a) for a in by.args):
                raise NoExample  # Whether x[i] moves with x[j] depends on whether i is j.
            self.value(by, env)
            store, key = self.table, (head(by),) + tuple(self.value(a, env) for a in by.args)
        else:
            raise NoExample
        at = store[key]
        if np.iscomplexobj(at) or isinstance(at, int) and not isinstance(at, bool) and key in self.places:
            raise NoExample
        # A function known only by name has a slope that these numbers do not have.
        if any(isinstance(n, wl.Call) and head(n) in self.terms and store is self.env and names(by) & set().union(*(names(a) for a in n.args)) for n in walk(args[0])):
            raise NoExample
        if isinstance(by, wl.Sym) and any(by.name in names(f) and head(f) == "Equal" for f in self.linked):
            raise NoExample  # Something else may move with it.
        shape = np.shape(at)

        def rate(place: Tuple[int, ...], step: float) -> Any:
            seen = []
            for sign in (1, -1):
                moved = np.array(at, dtype=float)
                moved[place] += sign * step
                store[key] = moved if shape else float(moved)
                seen.append(self.value(args[0], env))
            store[key] = at
            if any(isinstance(v, Row) for v in seen):
                raise NoExample
            return (np.asarray(seen[0]) - np.asarray(seen[1])) / (2 * step)

        def best(place: Tuple[int, ...]) -> Any:
            h = 4e-3
            a, b, c = rate(place, h), rate(place, h / 2), rate(place, h / 4)
            first, second = (4 * b - a) / 3, (4 * c - b) / 3
            return (16 * second - first) / 15

        try:
            table = [best(place) for place in np.ndindex(*shape)]
        finally:
            store[key] = at
        if not shape:
            return table[0] if np.ndim(table[0]) else complex(table[0])
        if np.ndim(table[0]):
            if len(shape) != 1 or np.ndim(table[0]) != 1:
                raise NoExample
            return np.array(table).T  # The Jacobian matrix, as Wolfram lays it out.
        return np.array(table).reshape(shape)

    # What is stated

    def truth(self, fact: Any) -> Optional[bool]:
        """Whether something stated holds here: None where that can't be worked out."""
        h = head(fact)
        try:
            if fact == wl.Sym("True"):
                return True
            if h in ("And", "Or", "Not"):
                each = [self.truth(a) for a in fact.args]
                if h == "Not":
                    return None if each[0] is None else not each[0]
                decided = h == "Or"
                return decided if decided in each else None if None in each else not decided
            if h == "Element":
                x, kind = self.value(fact.args[0], {}), getattr(fact.args[1], "name", "")
                if isinstance(x, Row):
                    return None
                flat = np.asarray(x, dtype=complex).ravel()
                real = bool(np.all(np.abs(flat.imag) <= 1e-12 * (1 + np.abs(flat))))
                if kind in ("Reals", "Complexes"):
                    return kind == "Complexes" or real
                table = {"PositiveReals": flat.real > 0, "NonNegativeReals": flat.real >= 0, "NegativeReals": flat.real < 0, "Integers": flat.real == np.round(flat.real)}
                table["PositiveIntegers"], table["NonNegativeIntegers"] = table["Integers"] & (flat.real > 0), table["Integers"] & (flat.real >= 0)
                return real and bool(np.all(table[kind])) if kind in table else None
            if h.endswith("MatrixQ") and len(fact.args) == 1:
                return self.has(h, self.value(fact.args[0], {}))
            if h in RELATIONS:
                x = [self.value(a, {}) for a in fact.args]
                results = [self.compared(h, a, b) for a, b in zip(x, x[1:])]
                return False if False in results else None if None in results else True
        except (NoExample, Unsettled, ArithmeticError, ValueError, TypeError, np.linalg.LinAlgError):
            pass
        return None

    def compared(self, h: str, a: Any, b: Any) -> Optional[bool]:
        a, b = (np.asarray(v.of if isinstance(v, Row) else v, dtype=complex) for v in (a, b))
        if a.shape != b.shape and a.ndim and b.ndim or not (np.all(np.isfinite(a)) and np.all(np.isfinite(b))):
            return None
        gap, scale = np.ravel(a - b), 1e-9 * max(1e-3, float(np.max(np.abs(a))), float(np.max(np.abs(b))))
        if h == "Equal":
            return bool(np.all(np.abs(gap) <= scale))
        if h == "Unequal":
            return bool(np.max(np.abs(gap)) > scale)
        if np.max(np.abs(gap.imag)) > scale:
            return None
        gap = gap.real
        return bool(np.all({"Less": gap < -scale, "LessEqual": gap <= scale, "Greater": gap > scale, "GreaterEqual": gap >= -scale}[h]))

    def has(self, h: str, m: Any) -> Optional[bool]:
        if not isinstance(m, np.ndarray) or m.ndim != 2 or m.shape[0] != m.shape[1]:
            return None
        one, eye = m.conj().T, np.eye(len(m))
        if h in ("PositiveDefiniteMatrixQ", "PositiveSemidefiniteMatrixQ"):
            low = float(np.min(np.linalg.eigvalsh((m + one) / 2)))
            return self.near(m, one, 1e-9) and (low > 1e-6 if h == "PositiveDefiniteMatrixQ" else low > -1e-9)
        return {"HermitianMatrixQ": lambda: self.near(m, one, 1e-9), "AntihermitianMatrixQ": lambda: self.near(m, -one, 1e-9), "SymmetricMatrixQ": lambda: self.near(m, m.T, 1e-9),
                "AntisymmetricMatrixQ": lambda: self.near(m, -m.T, 1e-9), "UnitaryMatrixQ": lambda: self.near(one @ m, eye, 1e-9), "DiagonalMatrixQ": lambda: self.near(m, np.diag(np.diag(m)), 1e-9),
                "OrthogonalMatrixQ": lambda: self.near(m.T @ m, eye, 1e-9) and self.near(m, m.conj(), 1e-9), "NormalMatrixQ": lambda: self.near(m @ one, one @ m, 1e-9),
                "InvertibleMatrixQ": lambda: bool(abs(np.linalg.det(m)) > 1e-6), "SquareMatrixQ": lambda: True, "MatrixQ": lambda: True}.get(h, lambda: None)()

    # Drawing

    def number(self, kind: str) -> Any:
        size = self.rng.randint(5, 150) / 50
        return {"real": size * self.rng.choice((1, -1)), "positive": size, "negative": -size, "part": self.rng.randint(5, 90) / 100, "minus": -self.rng.randint(5, 90) / 100, "integer": self.rng.randint(1, 5), "above": 1 + size}[kind]

    def drawn(self, name: str, kind: str) -> Any:
        if name not in self.objects:
            return self.number(kind)
        sort, dims, real = self.objects[name]
        real = real or name in self.unstated and self.open_sign == "positive"
        shape = tuple(self.value(d, {}) for d in dims)
        if not all(isinstance(d, int) and 0 < d <= 16 for d in shape):
            raise NoExample
        sign = "positive" if kind in ("positive", "rows", "parts") else "real"
        m = np.array([self.number(sign) for _ in range(int(np.prod(shape)))]).reshape(shape)
        if not real and sign == "real":
            m = m + 1j * np.array([self.number("real") for _ in range(int(np.prod(shape)))]).reshape(shape)
        if sort == "vector":
            return m / np.linalg.norm(m) if kind == "unit" else m / np.sum(m) if kind == "parts" else m
        if kind in ("any", "positive"):
            return m
        if kind == "rows":
            return m / np.sum(m, axis=1, keepdims=True)
        if kind == "small":
            return m / (6 * max(shape))
        if shape[0] != shape[1]:
            raise ValueError
        one = m.conj().T
        if kind == "unitary":
            return np.linalg.qr(m)[0]
        positive = m @ one / shape[0] + np.eye(shape[0]) / 5
        return {"hermitian": lambda: (m + one) / 2, "symmetric": lambda: (m + m.T) / 2, "antihermitian": lambda: (m - one) / 2, "antisymmetric": lambda: (m - m.T) / 2, "pd": lambda: positive,
                "diagonal": lambda: np.diag(np.diag(m)), "state": lambda: positive / np.trace(positive), "projector": lambda: np.outer(m[0], m[0].conj()) / np.vdot(m[0], m[0])}[kind]()

    def styles(self, name: str) -> List[str]:
        """The kinds of value that meet what is stated of this name alone."""
        mine = [f for f in self.linked if names(f) - set(self.sizes) == {name} and not {n.head.name for n in walk(f) if isinstance(n, wl.Call) and isinstance(n.head, wl.Sym)} & self.terms]
        sort = self.objects[name][0] if name in self.objects else "scalar"
        if name in self.places:
            return ["integer"]
        good = []
        for kind in self.KINDS[sort]:
            for _ in range(4):
                try:
                    self.env[name] = self.drawn(name, kind)
                except ValueError:
                    break
                if all(self.truth(f) is not False for f in mine):
                    good.append(kind)
                    break
        if not good:
            raise NoExample
        if sort == "scalar" and name in self.free and self.open_sign == "positive":
            return ["positive"]
        return good

    def repaired(self, fact: Any, order: Sequence[str]) -> bool:
        """An equation made true by moving one name that enters it linearly."""
        if head(fact) != "Equal" or len(fact.args) != 2:
            return False
        gap_of = call("Plus", fact.args[0], call("Times", wl.Num("-1"), fact.args[1]))
        # A function's value, as p[A, B], that is given by a formula is set to it.
        for one, other in (fact.args, fact.args[::-1]):
            if isinstance(one, wl.Call) and head(one) in self.terms and not wl._ast_contains_node(other, one):
                try:
                    self.table[(head(one),) + tuple(self.value(a, {}) for a in one.args)] = self.value(other, {})
                    return True
                except (NoExample, Unsettled):
                    return False
        for name in order:
            if name not in names(fact) or name in self.sizes:
                continue
            at = self.env[name]
            try:
                units = [np.eye(1)[0][0]] if not np.ndim(at) else [u.reshape(np.shape(at)) for u in np.eye(int(np.size(at)))]
                if name in self.objects and np.iscomplexobj(at):
                    units = units + [1j * u for u in units]

                def gap(x: Any) -> Any:
                    self.env[name] = x
                    seen = np.ravel(np.asarray(self.value(gap_of, {}), dtype=complex))
                    return np.concatenate([seen.real, seen.imag])

                start = gap(at)
                columns = [gap(at + u) - start for u in units]
                if np.max(np.abs(gap(at + sum(units[1:], units[0])) - start - sum(columns[1:], columns[0]))) > 1e-9 * max(1.0, float(np.max(np.abs(start)))):
                    raise ValueError
                move = np.linalg.lstsq(np.array(columns).T, -start, rcond=1e-9)[0]
                new = at + sum(c * u for c, u in zip(move, units))
                left = gap(new)
                # The zero vector solves A . v == l v, but that shows nothing.
                if np.max(np.abs(left)) > 1e-10 * max(1.0, float(np.max(np.abs(start)))) or self.size(new) < 1e-6 or self.size(new) > 1e4:
                    raise ValueError
                self.env[name] = new if np.ndim(new) else float(np.real(new))
                return True
            except (NoExample, Unsettled, ValueError, TypeError, ArithmeticError, np.linalg.LinAlgError):
                self.env[name] = at
        return False

    def draw(self, size: Sequence[int], first: bool) -> bool:
        self.env, self.table, self.tail = dict(zip(self.sizes, size)), {}, {}
        order = sorted(self.objects) + self.scalars
        for name in order:
            kinds = self.kinds.setdefault((tuple(size), name, self.open_sign), None) or self.styles(name)
            self.kinds[(tuple(size), name, self.open_sign)] = kinds
            small = [k for k in kinds if k in ("small", "rows", "part", "minus")]
            pool = small if self.unsettled >= 2 and small else kinds
            if name in self.scalars:
                # Both signs of every number, in all combinations of three, and not only where chance has it: Sqrt[g^2] is not g.
                below = [k for k in pool if k in ("negative", "minus")]
                pool = below if below and self.agree >> self.scalars.index(name) % 3 & 1 else [k for k in pool if k not in below] or pool
            if name in self.places and self.alike and self.alike[0] is not None:
                self.env[name] = self.alike[0]  # Two places may be the same one.
                continue
            self.env[name] = self.drawn(name, pool[0] if first and name not in self.scalars else self.rng.choice(pool))
            if name in self.places and self.alike:
                self.alike[0] = self.env[name]
        for _ in range(3):
            wrong = [f for f in self.linked if self.truth(f) is False]
            if not wrong:
                return True
            for f in wrong:
                if not self.repaired(f, self.rng.sample(order, len(order))) and head(f) in RELATIONS - {"Equal"}:
                    # A term such as p[B], stated to be positive, is drawn again.
                    for n in walk(f):
                        if head(n) in self.terms and self.truth(f) is False:
                            key = (head(n),) + tuple(self.value(a, {}) for a in n.args)
                            for _ in range(8):
                                self.table[key] = self.number(self.rng.choice(("positive", "negative", "part")))
                                if self.truth(f) is not False:
                                    break
        if self.open_sign == "positive" and any(not np.real(self.env[s]) > 0 for s in self.free):
            return False
        return all(self.truth(f) is not False for f in self.linked)

    def run(self) -> Optional[Dict[str, Any]]:
        self.kinds: Dict[Any, Any] = {}
        self.unsettled = 0
        tuples = []
        for size in itertools.product((2, 3), repeat=len(self.sizes)):
            self.env, self.table = dict(zip(self.sizes, size)), {}
            if all(self.truth(f) is not False for f in self.linked if names(f) <= set(self.sizes)):
                tuples.append(size)
        if not tuples:
            return None
        found = self.tries(tuples)
        # A name of which nothing is said, or entries not said to be complex, may be meant to be positive or real: then nothing is shown.
        if found and "differs" in found and (self.free or self.unstated & set(self.objects)):
            self.open_sign = "positive"
            found = self.tries(tuples)
            if found is None or "agrees" in found:
                return None
        return found

    def tries(self, tuples: Sequence[Sequence[int]]) -> Optional[Dict[str, Any]]:
        agree, used, tried = 0, [], 0
        self.agree = 0
        fine, rough = (1e-6, 1e-3) if self.slopes else (1e-9, 1e-6)
        # Random numbers meet a false inequality now and then, so eight examples would let one pass by luck. Two sides are never equal by luck.
        wanted, enough = (40, 20) if self.claim else (8, 5)
        while agree < wanted and tried < 22 + wanted + min(self.unsettled, 90):
            size = tuples[tried % len(tuples)]
            tried += 1
            # The terms of an endless sum end in zeros, or in one number that stays: a[1] is the sum of a[i] - a[i + 1] only for the first.
            self.steady, self.alike = tried % 2 == 0, [None] if tried % 4 in (2, 3) else []
            try:
                if not self.draw(size, tried <= len(tuples)):
                    continue
                if self.claim:
                    held = self.truth(self.sides[0])
                    if held is None:
                        return None
                    same = held
                    left = right = None
                else:
                    left, right = (self.value(s, {}) for s in self.sides)
                    for a, b in ((left, right), (right, left)):
                        if isinstance(a, (int, float, complex)) and a == 0 and isinstance(b, (np.ndarray, Row)):
                            left, right = (b, Row(0 * b.of) if isinstance(b, Row) else 0 * b)
                    if isinstance(left, bool) or isinstance(right, bool) or not (math.isfinite(self.size(left)) and math.isfinite(self.size(right))):
                        return None
                    if self.near(left, right, fine):
                        same = True
                    elif self.slopes and np.ndim(left) == 2 and np.ndim(right) == 2 and self.near(left, right.T, fine):
                        return {"layout": True}
                    elif isinstance(left, Row) != isinstance(right, Row) or np.shape(getattr(left, "of", left)) != np.shape(getattr(right, "of", right)):
                        return None
                    elif self.near(left, right, rough):
                        continue
                    else:
                        same = False
                if any(self.truth(f) is False for f in self.linked):
                    continue
            except Unsettled:
                self.unsettled += 1
                continue
            except (ArithmeticError, ValueError, np.linalg.LinAlgError):
                continue
            if same:
                agree += 1
                self.agree = agree
                if size not in used:
                    used.append(size)
                continue
            unread = [f for f in self.linked if self.truth(f) is None]
            return {"differs": (left, right), "at": {k: v for k, v in self.env.items()}, "terms": dict(self.table), "unread": unread, "claim": self.claim, "heads": sorted(self.terms)}
        return {"agrees": agree, "sizes": [list(zip(self.sizes, s)) for s in used], "unsettled": self.unsettled} if agree >= enough else None


def tried(sides: Sequence[Any], facts: Sequence[Any], rng: random.Random, seconds: float) -> Optional[Dict[str, Any]]:
    """The step in concrete examples, or None where they can't be made or show nothing."""
    try:
        with np.errstate(all="ignore"):
            return Example(sides, facts, rng, seconds).run()
    except (NoExample, Unsettled, ArithmeticError, ValueError, TypeError, IndexError, KeyError, AttributeError, RecursionError):
        return None


# Averages over a few outcomes

def outcomes(sides: Sequence[Any], facts: Sequence[Any], rng: random.Random, seconds: float) -> Optional[Dict[str, Any]]:
    """Averages of averages, as in E[E[X | Y]] == E[X], and of a sample x[1], ..., x[n], over a few outcomes with random chances. E[X | Y]
    is the average over the outcomes that share the value of Y, so Y takes fewer values than X."""
    try:
        return _outcomes([rebuilt(s, named_part) for s in sides], [p for f in facts for p in parts(rebuilt(f, named_part))], rng, time.monotonic() + seconds)
    except (NoExample, Unsettled, ArithmeticError, ValueError, TypeError, IndexError, KeyError, AttributeError, RecursionError):
        return None


def _outcomes(sides: List[Any], facts: List[Any], rng: random.Random, until: float) -> Optional[Dict[str, Any]]:
    whole = wl.Lst(tuple(sides))
    known = {"Plus", "Times", "Divide", "Power", "Sum", "Log", "Exp", "Sqrt", "Abs", "Conditioned", "And", "Or", "Not"} | AVERAGES | RELATIONS
    said = [n for f in facts for n in [f] if head(n) in ("RandomQuantity", "Independent")]
    if any(len(n.args) > 1 and not all(isinstance(a, wl.Sym) for a in n.args) and head(n) == "RandomQuantity" for n in said):
        raise NoExample  # A density is stated, so what is random is known better than this.
    chance = {a.name if isinstance(a, wl.Sym) else head(a) for n in said for a in n.args if isinstance(a, wl.Sym) or isinstance(a, wl.Call) and names(a.head)}
    if any(isinstance(a, wl.Lst) for n in said for a in n.args):
        raise NoExample
    for n in walk(whole):
        if isinstance(n, wl.Call) and head(n) not in known and head(n) not in chance:
            raise NoExample
        if head(n) in AVERAGES and len(n.args) != (2 if head(n) == "Covariance" else 1):
            raise NoExample
    sample = {head(n) for n in walk(whole) if isinstance(n, wl.Call) and head(n) in chance}
    givens = [n.args[1] for n in walk(whole) if head(n) == "Conditioned"]
    coarse = {x for g in givens for x in names(g)} & chance
    plain = (names(whole) & chance) - sample
    if not sample and not any(isinstance(g, wl.Sym) and g.name in chance for g in givens):
        raise NoExample
    if sample and (len(sample) > 1 or plain):
        raise NoExample
    running = {i.items[0].name for n in walk(whole) if head(n) == "Sum" for i in n.args[1:] if isinstance(i, wl.Lst) and isinstance(i.items[0], wl.Sym)}
    sizes = {x for n in walk(whole) if head(n) == "Sum" for i in n.args[1:] if isinstance(i, wl.Lst) for e in i.items[1:] for x in names(e)} - running
    if len(sizes) > 1 or sample and not sizes:
        raise NoExample
    others = names(whole) - running - sizes - chance
    apart = [[a.name for a in n.args] for n in said if head(n) == "Independent" and all(isinstance(a, wl.Sym) for a in n.args)]
    pairs_apart = any(head(n) == "Independent" and any(isinstance(a, wl.Call) and head(a) in sample for a in n.args) for n in said)
    if apart and not sample and (len(apart) > 1 or set(apart[0]) != plain):
        raise NoExample
    rest = [f for f in facts if head(f) not in ("RandomQuantity", "Independent") and names(f) & (chance | others)]
    kinds = {}
    for x in others | chance:
        mine = [f for f in rest if names(f) == {x}]
        kinds[x] = "positive" if any(head(f) in ("Greater", "GreaterEqual", "Less", "LessEqual") for f in mine) else "real"

    def number(x: str) -> Fraction:
        size = Fraction(rng.randint(1, 60), 10)
        return size if kinds.get(x) == "positive" else size * rng.choice((1, -1))

    def shares(k: int) -> List[Fraction]:
        drawn = [rng.randint(1, 9) for _ in range(k)]
        return [Fraction(d, sum(drawn)) for d in drawn]

    def lists(which: Sequence[str]) -> List[Tuple[Fraction, Dict[str, Any]]]:
        outer = [(p, {x: number(x) for x in which if x in coarse}) for p in shares(3)]
        inner = [x for x in which if x not in coarse]
        return [(p * q, {**one, **{x: number(x) for x in inner}}) for p, one in outer for q in shares(2)] if inner else outer

    def value(node: Any, env: Dict[str, Any], all_: List[Tuple[Fraction, Dict[str, Any]]]) -> Any:
        if time.monotonic() > until:
            raise NoExample
        if isinstance(node, wl.Num):
            return Fraction(node.raw) if "*" not in node.raw else float(node.raw.replace("*^", "e"))
        if isinstance(node, wl.Sym):
            if node.name in env:
                return env[node.name]
            if node.name in ("Pi", "E"):
                return _NUMBERS[node.name]
            raise NoExample
        h, args = head(node), node.args
        if h in sample:
            k = value(args[0], env, all_)
            return env[h][int(k) - 1]
        if h == "Sum":
            item = args[1]
            if len(args) != 2 or not isinstance(item, wl.Lst) or len(item.items) not in (2, 3):
                raise NoExample
            low = value(item.items[1], env, all_) if len(item.items) == 3 else 1
            return sum((value(args[0], {**env, item.items[0].name: Fraction(k)}, all_) for k in range(int(low), int(value(item.items[-1], env, all_)) + 1)), Fraction(0))
        if h in AVERAGES:
            fixed = {k: v for k, v in env.items() if k not in chance}

            def mean(body: Any, given: Any) -> Any:
                pool = all_
                if given is not None:
                    if isinstance(given, wl.Call) and head(given) in RELATIONS | {"And", "Or", "Not"}:
                        pool = [(p, o) for p, o in all_ if value(given, {**fixed, **o}, all_) is True]
                    else:
                        here = value(given, env, all_)
                        pool = [(p, o) for p, o in all_ if value(given, {**fixed, **o}, all_) == here]
                weight = sum(p for p, _ in pool)
                if not weight:
                    raise NoExample
                return sum(p * body({**fixed, **o}) for p, o in pool) / weight

            first = args[0]
            given = first.args[1] if head(first) == "Conditioned" else None
            first = first.args[0] if given is not None else first
            of = lambda e: value(first, e, all_)
            if h == "Probability":
                return mean(lambda e: Fraction(int(of(e) is True)), given)
            if h == "Expectation":
                return mean(of, given)
            if h == "Covariance":
                other = lambda e: value(args[1], e, all_)
                return mean(lambda e: of(e) * other(e), None) - mean(of, None) * mean(other, None)
            spread = mean(lambda e: of(e) ** 2, given) - mean(of, given) ** 2
            return spread if h == "Variance" else math.sqrt(spread)
        x = [value(a, env, all_) for a in args]
        if h in RELATIONS:
            slack = 0 if all(isinstance(v, Fraction) for v in x) else 1e-12
            test = {"Equal": lambda a, b: abs(a - b) <= slack, "Unequal": lambda a, b: abs(a - b) > slack, "Less": lambda a, b: a < b - slack, "LessEqual": lambda a, b: a <= b + slack,
                    "Greater": lambda a, b: a > b + slack, "GreaterEqual": lambda a, b: a >= b - slack}[h]
            return all(test(a, b) for a, b in zip(x, x[1:]))
        if h in ("And", "Or", "Not"):
            return {"And": all(x), "Or": any(x), "Not": not x[0]}[h]
        if h in ("Plus", "Times"):
            total = x[0]
            for v in x[1:]:
                total = total + v if h == "Plus" else total * v
            return total
        if h == "Divide":
            return x[0] / x[1]
        if h == "Power":
            return x[0] ** int(x[1]) if isinstance(x[1], Fraction) and x[1].denominator == 1 else float(x[0]) ** float(x[1]) if x[0] > 0 else _refuse()
        if h in ("Log", "Exp", "Sqrt", "Abs") and len(x) == 1:
            return abs(x[0]) if h == "Abs" else {"Log": math.log, "Exp": math.exp, "Sqrt": math.sqrt}[h](x[0])
        raise NoExample

    agree, used = 0, []
    for turn in range(12 if len(sides) == 2 else 40):  # A false inequality is met by luck now and then.
        size = 2 + turn % 2
        if sample:
            name = next(iter(sample))
            one = [(p, number(name)) for p in shares(3)]
            spread = []
            for chosen in itertools.product(one, repeat=size):
                weight = Fraction(1)
                for p, _ in chosen:
                    weight *= p
                spread.append((weight, {name: [v for _, v in chosen]}))
        elif apart:
            spread = []
            for chosen in itertools.product(*(lists([x]) for x in sorted(plain))):
                weight, joined = Fraction(1), {}  # type: Fraction, Dict[str, Any]
                for p, o in chosen:
                    weight, joined = weight * p, {**joined, **o}
                spread.append((weight, joined))
        else:
            spread = lists(sorted(plain))
        env = {**{x: number(x) for x in others}, **{x: Fraction(size) for x in sizes}}
        for f in rest:
            if names(f) & chance and not any(head(n) in AVERAGES for n in walk(f)):
                if not all(value(f, {**env, **o}, spread) is True for _, o in spread) if head(f) != "Element" else False:
                    break
            elif head(f) != "Element" and value(f, env, spread) is not True:
                break
        else:
            got = [value(s, env, spread) for s in sides]
            if len(got) == 1:
                same = got[0] is True
            else:
                same = abs(got[0] - got[1]) <= (0 if all(isinstance(g, Fraction) for g in got) else 1e-10 * max(1.0, abs(float(got[0]))))
            if not same:
                return {"differs": tuple(got), "sample": sorted(sample), "claim": len(got) == 1}
            agree += 1
            if sizes and size not in used:
                used.append(size)
    return {"agrees": agree, "sample": sorted(sample), "stated": pairs_apart} if agree >= (6 if len(sides) == 2 else 20) else None


def _refuse() -> Any:
    raise NoExample


# Rewriting before a step is checked

def _density(law: Any, x: Any) -> Optional[Tuple[Any, Any, Any, bool, List[Any]]]:
    """A named distribution's density, its range, whether x is a whole number, and what its parameters have to be."""
    num, zero = wl.Num, wl.Num("0")
    minus = lambda a: call("Times", num("-1"), a)
    p, real = law.args if isinstance(law, wl.Call) else (), lambda a: call("Element", a, wl.Sym("Reals"))
    kind = head(law)
    if kind == "NormalDistribution" and len(p) in (0, 2):
        m, s = p if p else (zero, num("1"))
        gap = call("Power", call("Plus", x, minus(m)), num("2"))
        body = call("Divide", call("Exp", minus(call("Divide", gap, call("Times", num("2"), call("Power", s, num("2")))))), call("Times", s, call("Sqrt", call("Times", num("2"), wl.Sym("Pi")))))
        return body, minus(wl.Sym("Infinity")), wl.Sym("Infinity"), False, [real(m), call("Greater", s, zero)]
    if kind == "ExponentialDistribution" and len(p) == 1:
        return call("Times", p[0], call("Exp", minus(call("Times", p[0], x)))), zero, wl.Sym("Infinity"), False, [call("Greater", p[0], zero)]
    if kind == "UniformDistribution" and len(p) == 1 and isinstance(p[0], wl.Lst) and len(p[0].items) == 2 and not isinstance(p[0].items[0], wl.Lst):
        a, b = p[0].items
        return call("Divide", num("1"), call("Plus", b, minus(a))), a, b, False, [real(a), real(b), call("Less", a, b)]
    if kind == "PoissonDistribution" and len(p) == 1:
        return call("Divide", call("Times", call("Power", p[0], x), call("Exp", minus(p[0]))), call("Factorial", x)), zero, wl.Sym("Infinity"), True, [call("Greater", p[0], zero)]
    if kind == "BernoulliDistribution" and len(p) == 1:
        body = call("Plus", call("Times", p[0], x), call("Times", call("Plus", num("1"), minus(p[0])), call("Plus", num("1"), minus(x))))
        return body, zero, num("1"), True, [call("LessEqual", zero, p[0]), call("LessEqual", p[0], num("1"))]
    return None


def with_laws(asts: Sequence[Any], facts: Sequence[Any]) -> Optional[Tuple[List[Any], Dict[int, Any]]]:
    """Averages over a named distribution written out as integrals or sums. Gives the new expressions, and what each of the facts that name a
    distribution now says of its parameters. None where nothing changes, or where an average has more in it than one such quantity."""
    laws: Dict[str, Any] = {}
    told: Dict[int, Any] = {}
    chance: Set[str] = set()
    for i, f in enumerate(facts):
        for p in parts(f):
            if head(p) == "Distributed":
                if not isinstance(p.args[0], wl.Sym) or p.args[0].name in laws or head(f) == "And" or _density(p.args[1], p.args[0]) is None:
                    return None
                laws[p.args[0].name] = p.args[1]
                told[i] = call("And", *_density(p.args[1], p.args[0])[4])
            elif head(p) in ("RandomQuantity", "Independent"):
                chance |= names(p)
                told.setdefault(i, wl.Sym("True"))
    changed = False

    def mean(body: Any, x: Any, law: Any) -> Any:
        nonlocal changed
        made = _density(law, x)
        if made is None or any(head(n) in AVERAGES or head(n) in ("Conditioned", "Distributed") for n in walk(body)) or (names(body) & (chance | set(laws))) - {x.name}:
            raise NoExample
        changed = True
        return call("Sum" if made[3] else "Integrate", call("Times", body, made[0]), wl.Lst((x, made[1], made[2])))

    def turned(node: Any) -> Any:
        h = head(node)
        if h not in AVERAGES:
            return node
        body, law = node.args[0], node.args[1] if len(node.args) == 2 and h != "Covariance" else None
        if law is not None:
            if head(law) != "Distributed" or not isinstance(law.args[0], wl.Sym):
                raise NoExample
            x, law = law.args
        else:
            inside = names(body) & (set(laws) | chance)
            if len(inside) != 1 or next(iter(inside)) not in laws:
                raise NoExample
            x = wl.Sym(next(iter(inside)))
            law = laws[x.name]
        if h == "Expectation":
            return mean(body, x, law)
        if h == "Variance":
            return call("Plus", mean(call("Power", body, wl.Num("2")), x, law), call("Times", wl.Num("-1"), call("Power", mean(body, x, law), wl.Num("2"))))
        raise NoExample

    try:
        out = [rebuilt(a, turned) for a in asts]
    except NoExample:
        return None
    if not changed or any(names(a) & (set(laws) | chance) - {n.args[1].items[0].name for n in walk(a) if head(n) in ("Integrate", "Sum") and isinstance(n.args[1], wl.Lst)} for a in out):
        return None
    return out, told


def with_slopes(asts: Sequence[Any], rules: Sequence[wl.Rule]) -> List[Any]:
    """s'[x] for a function that the definitions give is the derivative of its formula."""
    given = {r.lhs.name: r for r in rules if isinstance(r.lhs, wl.Sym) and len(r.params) == 1}

    def turned(node: Any) -> Any:
        if isinstance(node, wl.Call) and isinstance(node.head, wl.Call) and isinstance(node.head.head, wl.Call) and head(node.head.head) == "Derivative" and len(node.args) == 1:
            order, of = node.head.head.args, node.head.args
            if len(order) == 1 and isinstance(order[0], wl.Num) and len(of) == 1 and isinstance(of[0], wl.Sym) and of[0].name in given and isinstance(node.args[0], wl.Sym):
                return call("D", wl.Call(of[0], node.args), wl.Lst((node.args[0], order[0])))
        return node

    return [rebuilt(a, turned) for a in asts]


def solutions(asts: Sequence[Any], facts: Sequence[Any], rules: Sequence[wl.Rule]) -> Tuple[List[wl.Rule], List[int]]:
    """The functions that the facts give, and which of the facts were used. x[t] == A Cos[w t] + B Sin[w t], said of every t, says which function x is. It is used so where the step takes a derivative of x: a value
    put in for x[t] alone would leave nothing to differentiate."""
    out: List[wl.Rule] = []
    used: List[int] = []
    flat = [p for f in facts for p in parts(f)]
    taken = {r.lhs.name for r in rules if isinstance(r.lhs, wl.Sym)} | {head(r.lhs) for r in rules}
    for i, p in enumerate(facts):
        if head(p) != "Equal" or len(p.args) != 2 or not isinstance(p.args[0], wl.Call):
            continue
        left, right = p.args
        f, args = head(left), left.args
        if f not in names(left.head) or f in taken or not all(isinstance(a, wl.Sym) for a in args) or len({a.name for a in args}) != len(args) or not all(a.name in names(right) for a in args) or f in names(right) or right in args:
            continue
        if sum(f in names(q) for q in flat) > 1:
            continue  # Something else is said of it too.
        slopes = [n for a in asts for n in walk(a) if head(n) == "D" and f in names(n.args[0])] + [n for a in asts for n in walk(a) if isinstance(n, wl.Call) and head(n) == "Derivative"]
        if slopes:
            out.append(wl.Rule(lhs=wl.Sym(f), params=tuple(a.name for a in args), rhs=right))
            used.append(i)
    return out, used


# What stays open

_KINDS = [({"O"}, "a series with a remainder"), (_EXTREMA | {"Maximize", "Minimize"}, "a greatest or least value"), ({"DSolve"}, "the solutions of a differential equation"),
          ({"Conditioned"}, "a conditional average or probability"), (AVERAGES | {"Distributed", "RandomQuantity"}, "an average"), ({"Limit"}, "a limit"),
          ({"Grad", "Div", "Curl", "Laplacian"}, "a derivative by a vector or a matrix"), ({"Norm", "Dot", "Tr", "Det", "Inverse", "MatrixExp", "MatrixPower", "KroneckerProduct", "PauliMatrix"}, "matrices or vectors")]


def unsupported(asts: Sequence[Any]) -> str:
    """Which kind of step this is that SymPy has no method for, or nothing."""
    heads = {head(n) for a in asts for n in walk(a)}
    kind = next((text for heads_of, text in _KINDS if heads & heads_of), "")
    return f"This step has {kind} in it of a form that Quod does not support with SymPy. Nothing was shown either way." if kind else ""
