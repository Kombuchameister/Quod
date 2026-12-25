"""Pure-Python Wolfram Language lexer, parser, AST transformer, and SymPy builder.

Nothing that is read here is run as code: no eval() or exec() is used, and text goes no further than plain_text().
"""
from __future__ import annotations

from dataclasses import dataclass, replace
import keyword
import re
from typing import Any, Dict, Iterable, List, Optional, Sequence, Set, Tuple, Union

import sympy as sp
from sympy.printing.latex import LatexPrinter

# Keep aligned with worker.wl's $blocked set.
BLOCKED_SYMBOLS: Set[str] = {
    "Run", "RunProcess", "StartProcess", "KillProcess",
    "Import", "ImportString", "ImportByteArray", "Get", "Needs",
    "Read", "ReadList", "ReadLine", "ReadString", "ReadByteArray",
    "OpenRead", "OpenWrite", "OpenAppend", "Put", "PutAppend",
    "Export", "Save", "DumpSave", "DeleteFile", "DeleteDirectory",
    "CreateDirectory", "CreateFile", "CopyFile", "RenameFile",
    "SetDirectory", "FileNames",
    "URLRead", "URLExecute", "URLFetch", "URLSubmit", "URLDownload", "URLSave",
    "SystemOpen", "Install", "LinkLaunch", "LinkCreate", "LinkConnect",
    "ExternalEvaluate", "StartExternalSession",
    "SocketConnect", "SocketListen", "SocketOpen", "SendMail",
    "Quit", "Exit", "ToExpression", "Symbol", "MakeExpression",
    "Uncompress", "BinaryDeserialize", "BinaryWrite", "WriteString", "Write",
    "CloudDeploy", "CloudEvaluate", "CloudPut", "CloudGet",
    "Environment", "SetEnvironment", "Names", "Definition",
    "LibraryFunctionLoad", "Interpreter", "Databin",
    "ServiceConnect", "ServiceExecute", "ResourceFunction", "ResourceObject",
    "LocalSubmit", "ParallelEvaluate", "LaunchKernels", "RemoteEvaluate",
    "SystemCredential", "Encrypt", "Decrypt",
    "$ScriptCommandLine", "$CommandLine", "$Context", "$ContextPath",
    "Context", "Contexts", "Begin", "BeginPackage", "End", "EndPackage",
    "Unprotect", "Protect", "SetAttributes", "Attributes",
    "OwnValues", "DownValues", "UpValues", "SubValues", "FormatValues",
    "DefaultValues", "NValues", "ClearAll", "Remove",
}

NAMED_CHARS: Dict[str, str] = {
    "Alpha": "alpha", "Beta": "beta", "Gamma": "gamma", "Delta": "delta",
    "Epsilon": "epsilon", "CurlyEpsilon": "varepsilon", "Zeta": "zeta",
    "Eta": "eta", "Theta": "theta", "CurlyTheta": "vartheta", "Iota": "iota",
    "Kappa": "kappa", "CurlyKappa": "varkappa", "Lambda": "lambda",
    "Mu": "mu", "Nu": "nu", "Xi": "xi", "Omicron": "o", "Pi": "pi",
    "CurlyPi": "varpi", "Rho": "rho", "CurlyRho": "varrho", "Sigma": "sigma",
    "FinalSigma": "varsigma", "Tau": "tau", "Upsilon": "upsilon",
    "Phi": "phi", "CurlyPhi": "varphi", "Chi": "chi", "Psi": "psi",
    "Omega": "omega", "Micro": "mu",
    "CapitalAlpha": "Alpha", "CapitalBeta": "Beta", "CapitalGamma": "Gamma",
    "CapitalDelta": "Delta", "CapitalEpsilon": "Epsilon",
    "CapitalZeta": "Zeta", "CapitalEta": "Eta", "CapitalTheta": "Theta",
    "CapitalIota": "Iota", "CapitalKappa": "Kappa",
    "CapitalLambda": "Lambda", "CapitalMu": "Mu", "CapitalNu": "Nu",
    "CapitalXi": "Xi", "CapitalOmicron": "Omicron", "CapitalPi": "Pi",
    "CapitalRho": "Rho", "CapitalSigma": "Sigma", "CapitalTau": "Tau",
    "CapitalUpsilon": "Upsilon", "CapitalPhi": "Phi", "CapitalChi": "Chi",
    "CapitalPsi": "Psi", "CapitalOmega": "Omega",
    "HBar": "hbar", "ScriptL": "ell", "Ell": "ell",
}

SPECIAL_NAMED_TOKENS: Dict[str, Tuple[str, str]] = {
    "Pi": ("IDENT", "Pi"),
    "Infinity": ("IDENT", "Infinity"),
    "ImaginaryI": ("IDENT", "I"),
    "ImaginaryJ": ("IDENT", "I"),
    "ExponentialE": ("IDENT", "E"),
    "Degree": ("IDENT", "Degree"),
    "LessEqual": ("OP", "<="),
    "GreaterEqual": ("OP", ">="),
    "NotEqual": ("OP", "!="),
    "Equal": ("OP", "=="),
    "Rule": ("OP", "->"),
    "RuleDelayed": ("OP", ":>"),
    "Times": ("OP", "*"),
    "CenterDot": ("OP", "."),
    "Element": ("OP", "\\[Element]"),
    "Distributed": ("OP", "\\[Distributed]"),
    "Conditioned": ("OP", "\\[Conditioned]"),
    "And": ("OP", "&&"),
    "Or": ("OP", "||"),
    "Not": ("OP", "!"),
}

GREEK_LATEX: Dict[str, str] = {
    "alpha": r"\alpha", "beta": r"\beta", "gamma": r"\gamma", "delta": r"\delta",
    "epsilon": r"\epsilon", "varepsilon": r"\varepsilon", "zeta": r"\zeta",
    "eta": r"\eta", "theta": r"\theta", "vartheta": r"\vartheta",
    "iota": r"\iota", "kappa": r"\kappa", "varkappa": r"\varkappa",
    "lambda": r"\lambda", "mu": r"\mu", "nu": r"\nu", "xi": r"\xi",
    "pi": r"\pi", "varpi": r"\varpi", "rho": r"\rho", "varrho": r"\varrho",
    "sigma": r"\sigma", "varsigma": r"\varsigma", "tau": r"\tau",
    "upsilon": r"\upsilon", "phi": r"\phi", "varphi": r"\varphi",
    "chi": r"\chi", "psi": r"\psi", "omega": r"\omega",
    "Gamma": r"\Gamma", "Delta": r"\Delta", "Theta": r"\Theta",
    "Lambda": r"\Lambda", "Xi": r"\Xi", "Pi": r"\Pi", "Sigma": r"\Sigma",
    "Upsilon": r"\Upsilon", "Phi": r"\Phi", "Psi": r"\Psi", "Omega": r"\Omega",
    "hbar": r"\hbar", "ell": r"\ell",
}

DOMAIN_NAMES: Set[str] = {
    "True", "False", "None", "Null", "Infinity", "Indeterminate",
    "ComplexInfinity", "Reals", "Integers", "Rationals", "Complexes",
    "Algebraics", "Primes", "Booleans", "PositiveReals", "NegativeReals",
    "NonNegativeReals", "NonPositiveReals", "PositiveIntegers",
    "NegativeIntegers", "NonNegativeIntegers", "NonPositiveIntegers",
    "PositiveRationals", "NegativeRationals", "NonNegativeRationals",
    "NonPositiveRationals",
    "Matrices", "Vectors", "Symmetric", "Antisymmetric", "Hermitian",
}

BUILTIN_FUNCS: Set[str] = {
    "Sqrt", "Exp", "Log", "Log10", "Log2", "Power", "Plus", "Times", "Divide",
    "Abs", "Sign", "Conjugate", "Re", "Im", "Arg", "Floor", "Ceiling", "Round",
    "Mod", "Max", "Min", "Piecewise", "UnitStep", "HeavisideTheta",
    "DiracDelta", "KroneckerDelta", "Factorial", "Binomial", "Pochhammer",
    "Sin", "Cos", "Tan", "Cot", "Sec", "Csc",
    "ArcSin", "ArcCos", "ArcTan", "ArcCot", "ArcSec", "ArcCsc",
    "Sinh", "Cosh", "Tanh", "Coth", "Sech", "Csch",
    "ArcSinh", "ArcCosh", "ArcTanh", "ArcCoth", "ArcSech", "ArcCsch",
    "Sinc", "Gamma", "LogGamma", "Beta", "PolyGamma", "Erf", "Erfc", "Erfi",
    "BesselJ", "BesselY", "BesselI", "BesselK", "HankelH1", "HankelH2",
    "AiryAi", "AiryBi", "LegendreP", "LegendreQ", "HermiteH", "LaguerreL",
    "ChebyshevT", "ChebyshevU", "Zeta", "PolyLog", "EllipticK", "EllipticE",
    "Hypergeometric2F1", "LambertW", "ProductLog",
    "ExpIntegralEi", "ExpIntegralE", "SinIntegral", "CosIntegral",
    "FresnelS", "FresnelC",
    "D", "Derivative", "Integrate", "NIntegrate", "Sum", "NSum",
    "Product", "NProduct", "Limit", "Series", "Normal", "Residue",
    "FourierTransform", "InverseFourierTransform",
    "LaplaceTransform", "InverseLaplaceTransform",
    "Dot", "Det", "Tr", "Transpose", "ConjugateTranspose", "Inverse",
    "IdentityMatrix", "DiagonalMatrix", "Eigenvalues", "Norm", "Cross",
    "NonCommutativeMultiply", "Commutator", "Anticommutator",
    "MatrixExp", "MatrixLog", "MatrixPower", "KroneckerProduct", "PseudoInverse",
    "Matrices", "Vectors", "Symmetric", "Antisymmetric", "Hermitian",
    "HermitianMatrixQ", "UnitaryMatrixQ", "SymmetricMatrixQ", "OrthogonalMatrixQ",
    "PositiveDefiniteMatrixQ", "PositiveSemidefiniteMatrixQ",
    "AntihermitianMatrixQ", "AntisymmetricMatrixQ", "DiagonalMatrixQ",
    "NormalMatrixQ", "InvertibleMatrixQ",
    "TensorReduce", "TensorExpand",
    "Total", "Table", "List", "Part", "Apply", "Flatten", "IntegerDigits", "If", "Superscript", "Function", "Subscript", "Hold",
    "HoldForm", "Evaluate", "Element",
    "And", "Or", "Not", "Implies", "Equal", "Unequal",
    "Less", "LessEqual", "Greater", "GreaterEqual", "Inequality",
    "SameQ", "UnsameQ", "Rule", "RuleDelayed", "ReplaceAll", "ReplaceRepeated",
    "Simplify", "FullSimplify", "Expand", "Factor", "Together", "Apart",
    "TrigExpand", "TrigReduce", "TrigSimplify", "ComplexExpand",
    "PowerExpand", "Cancel", "Collect", "N", "Rational", "Complex",
    "ConditionalExpression", "Pi", "E", "I", "Infinity", "ComplexInfinity",
    "GoldenRatio", "EulerGamma", "Degree", "True", "False",
    "Reals", "Integers", "Rationals", "Complexes",
    "PositiveReals", "NegativeReals", "NonNegativeReals", "NonPositiveReals",
    "PositiveIntegers", "NegativeIntegers", "NonNegativeIntegers",
    "NonPositiveIntegers", "PositiveRationals", "NegativeRationals",
    "NonNegativeRationals", "NonPositiveRationals",
}


class WLParseError(ValueError):
    """Raised when Wolfram Language code cannot be parsed or translated."""


class WLIgnoredCondition(WLParseError):
    """Raised for a condition that stands where a sum, product or integral would not use it: the message, and the condition as an AST."""


class WLBlockedError(ValueError):
    """Raised when blocked host/IO/process symbols appear in input."""


# --- AST nodes ---

@dataclass(frozen=True)
class Sym:
    name: str
    latex: str = ""
    display: str = ""


@dataclass(frozen=True)
class Num:
    raw: str
    is_real: bool = False


@dataclass(frozen=True)
class Str:
    value: str


@dataclass(frozen=True)
class Call:
    head: Any
    args: Tuple[Any, ...]


@dataclass(frozen=True)
class Lst:
    items: Tuple[Any, ...]


@dataclass(frozen=True)
class Token:
    kind: str  # IDENT, NUMBER, STRING, OP, LPAREN, RPAREN, LBRACKET, RBRACKET, LBRACE, RBRACE, DBLBRACKET, DBLRBRACE, COMMA, SEMI, PRIME, EOF
    value: str
    pos: int


def _named_char_to_ident(name: str) -> str:
    if name in NAMED_CHARS:
        return f"WL_{NAMED_CHARS[name]}"
    return f"WL_{name}"


def _ident_to_latex(name: str) -> str:
    if name.startswith("WL_"):
        stem = name[3:]
        if stem in GREEK_LATEX:
            return GREEK_LATEX[stem]
        return stem
    m = re.fullmatch(r"cap([A-Z])", name)
    if m:
        return m.group(1)
    if len(name) > 1 and name.isalpha() and name not in ("sin", "cos", "tan"):
        return rf"\text{{{name}}}"
    return name


def _ident_to_display(name: str) -> str:
    if name.startswith("WL_"):
        stem = name[3:]
        if stem in GREEK_LATEX:
            return stem
        return stem
    m = re.fullmatch(r"cap([A-Z])", name)
    if m:
        return m.group(1)
    return name


def tokenize(source: str) -> List[Token]:
    tokens: List[Token] = []
    i = 0
    n = len(source)
    multi_ops = ["===", "=!=", "//.", "->", ":>", "/.", "==", "!=", "<=", ">=", "&&", "||", ";;", "**", "@@"]

    while i < n:
        ch = source[i]
        # Whitespace
        if ch.isspace():
            i += 1
            continue
        # WL comments (* ... *) (nestable)
        if ch == "(" and i + 1 < n and source[i + 1] == "*":
            depth = 1
            i += 2
            while i < n and depth > 0:
                if source[i] == "(" and i + 1 < n and source[i + 1] == "*":
                    depth += 1
                    i += 2
                elif source[i] == "*" and i + 1 < n and source[i + 1] == ")":
                    depth -= 1
                    i += 2
                else:
                    i += 1
            if depth != 0:
                raise WLParseError("The code does not parse as Wolfram Language: unclosed comment.")
            continue
        # Strings
        if ch == '"':
            start = i
            i += 1
            buf = []
            while i < n and source[i] != '"':
                if source[i] == "\\" and i + 1 < n:
                    nxt = source[i + 1]
                    if nxt == "n":
                        buf.append("\n")
                    elif nxt == "t":
                        buf.append("\t")
                    elif nxt == "r":
                        buf.append("\r")
                    else:
                        buf.append(nxt)
                    i += 2
                else:
                    buf.append(source[i])
                    i += 1
            if i >= n:
                raise WLParseError(f"Unclosed string literal starting at character {start + 1}.")
            i += 1
            tokens.append(Token("STRING", "".join(buf), start))
            continue
        # Numbers (including .5, 6.6*^-34, 1.2e-5)
        if ch.isdigit() or (ch == "." and i + 1 < n and source[i + 1].isdigit()):
            start = i
            has_dot = False
            while i < n and source[i].isdigit():
                i += 1
            if i < n and source[i] == ".":
                has_dot = True
                i += 1
                while i < n and source[i].isdigit():
                    i += 1
            # WL scientific notation: *^
            if i + 1 < n and source[i : i + 2] == "*^":
                j = i + 2
                if j < n and source[j] in "+-":
                    j += 1
                if j < n and source[j].isdigit():
                    while j < n and source[j].isdigit():
                        j += 1
                    i = j
                    tokens.append(Token("NUMBER", source[start:i], start))
                    continue
            # Standard scientific notation: e-3 / E+4 (only if followed by digits, not e*x or E)
            if i < n and source[i] in "eE":
                j = i + 1
                if j < n and source[j] in "+-":
                    j += 1
                if j < n and source[j].isdigit():
                    while j < n and source[j].isdigit():
                        j += 1
                    i = j
                    tokens.append(Token("NUMBER", source[start:i], start))
                    continue
            tokens.append(Token("NUMBER", source[start:i], start))
            continue
        # Identifiers and WL named characters \[Omega]
        if ch.isalpha() or ch in ("$", "_") or (ch == "\\" and i + 1 < n and source[i + 1] == "["):
            start = i
            # Check standalone special named token first
            if ch == "\\" and i + 1 < n and source[i + 1] == "[":
                end_br = source.find("]", i + 2)
                if end_br == -1:
                    raise WLParseError(f"Unclosed named character at character {start + 1}.")
                cname = source[i + 2 : end_br]
                if cname in SPECIAL_NAMED_TOKENS:
                    kind, val = SPECIAL_NAMED_TOKENS[cname]
                    tokens.append(Token(kind, val, start))
                    i = end_br + 1
                    continue
            parts: List[str] = []
            raw_parts: List[str] = []
            while i < n:
                c = source[i]
                if c == "\\" and i + 1 < n and source[i + 1] == "[":
                    end_br = source.find("]", i + 2)
                    if end_br == -1:
                        raise WLParseError(f"Unclosed named character at character {i + 1}.")
                    cname = source[i + 2 : end_br]
                    if cname in SPECIAL_NAMED_TOKENS:
                        break
                    parts.append(_named_char_to_ident(cname) if not parts else ("_" + NAMED_CHARS.get(cname, cname)))
                    raw_parts.append(f"\\[{cname}]")
                    i = end_br + 1
                elif c.isalnum() or c in ("$", "`"):
                    parts.append(c)
                    raw_parts.append(c)
                    i += 1
                elif c == "_":
                    # Bare underscore is a WL pattern, not a variable name.
                    j = i + 1
                    while j < n and (source[j].isalnum() or source[j] == "_"):
                        j += 1
                    bad = "".join(raw_parts) + source[i:j]
                    raise WLParseError(
                        f'The code uses an underscore in a name, such as {bad}: in Wolfram Language that '
                        'makes a pattern, not a variable, so nothing was worked out. Write it as Subscript[k, "E"] and run it again.'
                    )
                else:
                    break
            ident = "".join(parts)
            # If the identifier contains context backtick, block non-System contexts
            if "`" in ident:
                if ident.startswith("System`"):
                    ident = ident[len("System`") :]
                else:
                    raise WLBlockedError(
                        f"Not allowed on this host: {ident}. Only computation runs here: host and external contexts are forbidden."
                    )
            if ident in BLOCKED_SYMBOLS:
                raise WLBlockedError(
                    f"Not allowed on this host: {ident}. Only computation runs here: no files, processes or network."
                )
            tokens.append(Token("IDENT", ident, start))
            continue
        # Multi-character operators
        matched = False
        for op in multi_ops:
            if source.startswith(op, i):
                tokens.append(Token("OP", op, i))
                i += len(op)
                matched = True
                break
        if matched:
            continue
        # Single-char punctuation/operators
        if ch == "(":
            tokens.append(Token("LPAREN", ch, i))
        elif ch == ")":
            tokens.append(Token("RPAREN", ch, i))
        elif ch == "[":
            tokens.append(Token("LBRACKET", ch, i))
        elif ch == "]":
            tokens.append(Token("RBRACKET", ch, i))
        elif ch == "{":
            tokens.append(Token("LBRACE", ch, i))
        elif ch == "}":
            tokens.append(Token("RBRACE", ch, i))
        elif ch == ",":
            tokens.append(Token("COMMA", ch, i))
        elif ch == ";":
            tokens.append(Token("SEMI", ch, i))
        elif ch == "'":
            tokens.append(Token("PRIME", ch, i))
        elif ch in "+-*/^!.<>=|&":
            tokens.append(Token("OP", ch, i))
        elif ch == "\\":
            raise WLParseError(f"Unsupported backslash sequence at character {i + 1}.")
        else:
            raise WLParseError(f"Unexpected character {ch!r} at character {i + 1}.")
        i += 1

    tokens.append(Token("EOF", "", n))
    return tokens


_STARTS_PRIMARY: Set[str] = {"IDENT", "NUMBER", "STRING", "LPAREN", "LBRACE"}


def _limit_target(node: Any) -> Tuple[Any, Any]:
    """The variable of a limit and what it goes to, from "x -> 0" or "{x -> 0}"."""
    if isinstance(node, Lst) and len(node.items) == 1:
        node = node.items[0]
    if isinstance(node, Call) and isinstance(node.head, Sym) and node.head.name in ("Rule", "RuleDelayed") and len(node.args) == 2:
        return node.args[0], node.args[1]
    raise WLParseError("Limit expects var -> point.")


def _limit_direction(node: Any) -> str:
    """SymPy's name for a limit's direction. Without one Wolfram takes both sides, where SymPy would take the one from above."""
    said = next((str(getattr(node, k)) for k in ("raw", "value", "name") if hasattr(node, k)), "")
    if isinstance(node, Call):
        # Minus one: the only direction that isn't a single word or number.
        said = "-1"
    if said in ("-1", "FromAbove"):
        return "+"
    if said in ("1", "FromBelow"):
        return "-"
    return "+-"


class _Parser:
    def __init__(self, tokens: List[Token], source: str):
        self.tokens = tokens
        self.source = source
        self.pos = 0

    def peek(self, offset: int = 0) -> Token:
        idx = self.pos + offset
        if idx < len(self.tokens):
            return self.tokens[idx]
        return self.tokens[-1]

    def eat(self, kind: Optional[str] = None, value: Optional[str] = None) -> Token:
        tok = self.peek()
        if kind is not None and tok.kind != kind:
            snippet = self.source[max(0, tok.pos - 20) : tok.pos + 10]
            raise WLParseError(
                f"The code does not parse as Wolfram Language: expected {kind} at character {tok.pos + 1}, got {tok.value!r} near {snippet!r}."
            )
        if value is not None and tok.value != value:
            snippet = self.source[max(0, tok.pos - 20) : tok.pos + 10]
            raise WLParseError(
                f"The code does not parse as Wolfram Language: expected {value!r} at character {tok.pos + 1}, got {tok.value!r} near {snippet!r}."
            )
        self.pos += 1
        return tok

    def parse(self) -> Any:
        if self.peek().kind == "EOF":
            raise WLParseError("Empty expression.")
        expr = self.parse_compound()
        if self.peek().kind != "EOF":
            tok = self.peek()
            snippet = self.source[max(0, tok.pos - 20) : tok.pos + 10]
            raise WLParseError(
                f"The code does not parse as Wolfram Language: unexpected {tok.value!r} at character {tok.pos + 1} near {snippet!r}."
            )
        return expr

    def parse_compound(self) -> Any:
        exprs = [self.parse_replace()]
        while self.peek().kind == "SEMI":
            self.eat("SEMI")
            if self.peek().kind in ("EOF", "RPAREN", "RBRACKET", "RBRACE", "COMMA"):
                break
            exprs.append(self.parse_replace())
        return exprs[-1]

    def parse_replace(self) -> Any:
        left = self.parse_rule()
        while self.peek().kind == "OP" and self.peek().value in ("/.", "//."):
            op = self.eat().value
            right = self.parse_rule()
            head = "ReplaceAll" if op == "/." else "ReplaceRepeated"
            left = Call(Sym(head), (left, right))
        return left

    def parse_alternatives(self) -> Any:
        """a | b, and a \\[Conditioned] b, which binds a little tighter. Both bind looser than || and tighter than ->."""
        items = [self.parse_conditioned()]
        while self.peek().kind == "OP" and self.peek().value == "|":
            self.eat()
            items.append(self.parse_conditioned())
        return items[0] if len(items) == 1 else Call(Sym("Alternatives"), tuple(items))

    def parse_conditioned(self) -> Any:
        left = self.parse_or()
        while self.peek().kind == "OP" and self.peek().value == "\\[Conditioned]":
            self.eat()
            left = Call(Sym("Conditioned"), (left, self.parse_or()))
        return left

    def parse_rule(self) -> Any:
        left = self.parse_alternatives()
        if self.peek().kind == "OP" and self.peek().value in ("->", ":>"):
            op = self.eat().value
            right = self.parse_rule()
            head = "Rule" if op == "->" else "RuleDelayed"
            return Call(Sym(head), (left, right))
        return left

    def parse_or(self) -> Any:
        items = [self.parse_and()]
        while self.peek().kind == "OP" and self.peek().value == "||":
            self.eat()
            items.append(self.parse_and())
        return items[0] if len(items) == 1 else Call(Sym("Or"), tuple(items))

    def parse_and(self) -> Any:
        items = [self.parse_not()]
        while self.peek().kind == "OP" and self.peek().value == "&&":
            self.eat()
            items.append(self.parse_not())
        return items[0] if len(items) == 1 else Call(Sym("And"), tuple(items))

    def parse_not(self) -> Any:
        if self.peek().kind == "OP" and self.peek().value == "!":
            self.eat()
            return Call(Sym("Not"), (self.parse_not(),))
        left = self.parse_comparison()
        while self.peek().kind == "OP" and self.peek().value in ("\\[Element]", "\\[Distributed]"):
            head = self.eat().value[2:-1]
            left = Call(Sym(head), (left, self.parse_comparison()))
        return left

    def parse_comparison(self) -> Any:
        rel_map = {
            "==": "Equal",
            "!=": "Unequal",
            "<": "Less",
            "<=": "LessEqual",
            ">": "Greater",
            ">=": "GreaterEqual",
            "===": "SameQ",
            "=!=": "UnsameQ",
        }
        first = self.parse_plus()
        chain: List[Tuple[str, Any]] = []
        while self.peek().kind == "OP" and self.peek().value in rel_map:
            op = self.eat().value
            rhs = self.parse_plus()
            chain.append((rel_map[op], rhs))
        if not chain:
            return first
        if len(chain) == 1:
            return Call(Sym(chain[0][0]), (first, chain[0][1]))
        # Chained comparison: a < b < c -> And[a < b, b < c]
        parts = []
        prev = first
        for head, rhs in chain:
            parts.append(Call(Sym(head), (prev, rhs)))
            prev = rhs
        return Call(Sym("And"), tuple(parts))

    def parse_plus(self) -> Any:
        left = self.parse_times()
        while self.peek().kind == "OP" and self.peek().value in ("+", "-"):
            op = self.eat().value
            right = self.parse_times()
            if op == "+":
                left = Call(Sym("Plus"), (left, right))
            else:
                left = Call(Sym("Plus"), (left, Call(Sym("Times"), (Num("-1"), right))))
        return left

    def _can_implicit_mul(self) -> bool:
        tok = self.peek()
        return tok.kind in _STARTS_PRIMARY

    def parse_times(self) -> Any:
        # Handle leading unary sign at term level so -x^2 parses as -(x^2)
        if self.peek().kind == "OP" and self.peek().value in ("+", "-"):
            op = self.eat().value
            term = self.parse_times()
            return term if op == "+" else Call(Sym("Times"), (Num("-1"), term))

        left = self.parse_ncmul()
        while True:
            tok = self.peek()
            if tok.kind == "OP" and tok.value == "*":
                self.eat()
                right = self._parse_signed_factor()
                left = Call(Sym("Times"), (left, right))
            elif tok.kind == "OP" and tok.value == "/":
                self.eat()
                right = self._parse_signed_factor()
                left = Call(Sym("Divide"), (left, right))
            elif self._can_implicit_mul():
                right = self.parse_ncmul()
                left = Call(Sym("Times"), (left, right))
            else:
                break
        return left

    def _parse_signed_factor(self) -> Any:
        if self.peek().kind == "OP" and self.peek().value in ("+", "-"):
            op = self.eat().value
            rhs = self._parse_signed_factor()
            return rhs if op == "+" else Call(Sym("Times"), (Num("-1"), rhs))
        return self.parse_ncmul()

    def parse_ncmul(self) -> Any:
        items = [self.parse_dot()]
        while self.peek().kind == "OP" and self.peek().value == "**":
            self.eat()
            items.append(self.parse_dot())
        return items[0] if len(items) == 1 else Call(Sym("NonCommutativeMultiply"), tuple(items))

    def parse_dot(self) -> Any:
        items = [self.parse_power()]
        while self.peek().kind == "OP" and self.peek().value == ".":
            self.eat()
            items.append(self.parse_power())
        return items[0] if len(items) == 1 else Call(Sym("Dot"), tuple(items))

    def parse_power(self) -> Any:
        base = self.parse_postfix()
        if self.peek().kind == "OP" and self.peek().value == "^":
            self.eat()
            # RHS of ^ allows unary sign: x^-2, Exp[-I w t]
            exp = self._parse_signed_power()
            return Call(Sym("Power"), (base, exp))
        return base

    def _parse_signed_power(self) -> Any:
        if self.peek().kind == "OP" and self.peek().value in ("+", "-"):
            op = self.eat().value
            rhs = self._parse_signed_power()
            return rhs if op == "+" else Call(Sym("Times"), (Num("-1"), rhs))
        return self.parse_power()

    def parse_postfix(self) -> Any:
        node = self.parse_primary()
        while True:
            tok = self.peek()
            if tok.kind == "LBRACKET" and self.peek(1).kind == "LBRACKET":
                self.eat("LBRACKET")
                self.eat("LBRACKET")
                indices: List[Any] = []
                if not (self.peek().kind == "RBRACKET" and self.peek(1).kind == "RBRACKET"):
                    indices.append(self.parse_compound())
                    while self.peek().kind == "COMMA":
                        self.eat("COMMA")
                        indices.append(self.parse_compound())
                self.eat("RBRACKET")
                self.eat("RBRACKET")
                node = Call(Sym("Part"), (node, *indices))
            elif tok.kind == "LBRACKET":
                self.eat("LBRACKET")
                args: List[Any] = []
                if self.peek().kind != "RBRACKET":
                    args.append(self.parse_compound())
                    while self.peek().kind == "COMMA":
                        self.eat("COMMA")
                        args.append(self.parse_compound())
                self.eat("RBRACKET")
                node = Call(node, tuple(args))
            elif tok.kind == "PRIME":
                order = 0
                while self.peek().kind == "PRIME":
                    self.eat("PRIME")
                    order += 1
                node = Call(Call(Sym("Derivative"), (Num(str(order)),)), (node,))
            elif tok.kind == "OP" and tok.value == "@@":
                self.eat()
                return Call(Sym("Apply"), (node, self.parse_postfix()))
            elif tok.kind == "OP" and tok.value == "!":
                # Distinguish postfix factorial from binary != (already tokenized as OP !=)
                # Only treat as factorial if next token isn't an expression starter in prefix position
                if self.peek(1).kind in ("EOF", "RPAREN", "RBRACKET", "RBRACE", "COMMA", "SEMI", "OP"):
                    self.eat()
                    node = Call(Sym("Factorial"), (node,))
                else:
                    break
            else:
                break
        return node

    def parse_primary(self) -> Any:
        tok = self.peek()
        if tok.kind == "NUMBER":
            self.eat()
            return Num(tok.value, is_real=("." in tok.value or "*^" in tok.value or "e" in tok.value.lower()))
        if tok.kind == "STRING":
            self.eat()
            return Str(tok.value)
        if tok.kind == "IDENT":
            self.eat()
            return Sym(tok.value)
        if tok.kind == "LPAREN":
            self.eat("LPAREN")
            expr = self.parse_compound()
            self.eat("RPAREN")
            return expr
        if tok.kind == "LBRACE":
            self.eat("LBRACE")
            items: List[Any] = []
            if self.peek().kind != "RBRACE":
                items.append(self.parse_compound())
                while self.peek().kind == "COMMA":
                    self.eat("COMMA")
                    if self.peek().kind == "RBRACE":
                        break
                    items.append(self.parse_compound())
            self.eat("RBRACE")
            return Lst(tuple(items))
        snippet = self.source[max(0, tok.pos - 20) : tok.pos + 10]
        raise WLParseError(
            f"The code does not parse as Wolfram Language: unexpected {tok.value or 'end of input'!r} at character {tok.pos + 1} near {snippet!r}."
        )


def parse_wl(source: str) -> Any:
    if not isinstance(source, str) or not source.strip():
        raise WLParseError("Empty expression.")
    tokens = tokenize(source)
    return _spread_elements(_Parser(tokens, source).parse())


def _spread_elements(node: Any) -> Any:
    """Element[a | b, Reals] says it of each: Element[a, Reals] && Element[b, Reals]. Matrices keep it as one declaration."""
    if isinstance(node, Lst):
        return Lst(tuple(_spread_elements(i) for i in node.items))
    if not isinstance(node, Call):
        return node
    args = tuple(_spread_elements(a) for a in node.args)
    if node.head == Sym("Element") and len(args) == 2 and isinstance(args[1], Sym) \
            and isinstance(args[0], Call) and args[0].head == Sym("Alternatives"):
        return Call(Sym("And"), tuple(Call(Sym("Element"), (a, args[1])) for a in args[0].args))
    if node.head == Sym("Element") and len(args) == 2 and isinstance(args[1], Sym) and args[1].name in DOMAIN_NAMES \
            and isinstance(args[0], Lst) and args[0].items and not any(isinstance(a, Lst) for a in args[0].items):
        each = tuple(Call(Sym("Element"), (a, args[1])) for a in args[0].items)  # Element[{a, b}, Reals]
        return each[0] if len(each) == 1 else Call(Sym("And"), each)
    # If[j != k, f[j], 1] is a function with two cases.
    if node.head == Sym("If") and len(args) == 3 and _is_relation(args[0]):
        return Call(Sym("Piecewise"), (Lst((Lst((args[1], args[0])),)), args[2]))
    return Call(_spread_elements(node.head), args)


_RELATIONS = {"Equal", "Unequal", "Less", "LessEqual", "Greater", "GreaterEqual"}


def _is_relation(node: Any) -> bool:
    if not (isinstance(node, Call) and isinstance(node.head, Sym)):
        return False
    return node.head.name in _RELATIONS or node.head.name in ("And", "Or", "Not") and all(_is_relation(a) for a in node.args)


# --- AST inspection & substitution ---

def _ast_contains_sym(node: Any, name: str) -> bool:
    if isinstance(node, Sym):
        return node.name == name
    if isinstance(node, Call):
        return _ast_contains_sym(node.head, name) or any(_ast_contains_sym(a, name) for a in node.args)
    if isinstance(node, Lst):
        return any(_ast_contains_sym(i, name) for i in node.items)
    return False


def _ast_contains_node(node: Any, target: Any) -> bool:
    if node == target:
        return True
    if isinstance(node, Call):
        return _ast_contains_node(node.head, target) or any(_ast_contains_node(a, target) for a in node.args)
    if isinstance(node, Lst):
        return any(_ast_contains_node(i, target) for i in node.items)
    return False


def _replace_ast(node: Any, mapping: Dict[str, Any]) -> Any:
    if isinstance(node, Sym) and node.name in mapping:
        return mapping[node.name]
    if isinstance(node, Call):
        return Call(_replace_ast(node.head, mapping), tuple(_replace_ast(a, mapping) for a in node.args))
    if isinstance(node, Lst):
        return Lst(tuple(_replace_ast(i, mapping) for i in node.items))
    return node


def _replace_part(node: Any, old: Any, new: Any) -> Any:
    if node == old:
        return new
    if isinstance(node, Call):
        return Call(_replace_part(node.head, old, new), tuple(_replace_part(a, old, new) for a in node.args))
    return Lst(tuple(_replace_part(i, old, new) for i in node.items)) if isinstance(node, Lst) else node


def _extract_subscript_key(node: Call) -> Tuple[str, ...]:
    parts = []
    for a in node.args:
        if isinstance(a, Sym):
            parts.append(a.name)
        elif isinstance(a, Num):
            parts.append(a.raw)
        elif isinstance(a, Str):
            parts.append(a.value)
        else:
            parts.append(str(_tidy_index(a)))  # t + 1 and 1 + t are one index.
    return tuple(parts)


def _index_text(node: Call, write: Any) -> Optional[str]:
    """An index such as t + 1 or 2 n - 1, or None for one of another form."""
    if not isinstance(node.head, Sym):
        return None
    if node.head.name == "Plus":
        out = ""
        for a in node.args:
            text = write(a)
            out += text if not out or text.startswith("-") else "+" + text
        return out
    if node.head.name == "Times" and len(node.args) == 2 and not any(isinstance(a, Call) and a.head == Sym("Plus") for a in node.args):
        first, second = write(node.args[0]), write(node.args[1])
        return "-" + second if first == "-1" else f"{first} {second}"
    return None


def _subscript_latex(node: Call) -> str:
    if not node.args:
        return ""
    base = _ast_to_simple_latex(node.args[0])
    subs = []
    for a in node.args[1:]:
        if isinstance(a, Str):
            subs.append(rf"\text{{{a.value}}}")
        else:
            subs.append(_ast_to_simple_latex(a))
    return f"{base}_{{{','.join(subs)}}}"


def _subscript_display(node: Call) -> str:
    if not node.args:
        return ""
    base = _ast_to_simple_display(node.args[0])
    subs = []
    for a in node.args[1:]:
        if isinstance(a, Str):
            subs.append(a.value)
        else:
            subs.append(_ast_to_simple_display(a))
    return f"{base}_{','.join(subs)}"


def _ast_to_simple_latex(node: Any) -> str:
    if isinstance(node, Sym):
        return _ident_to_latex(node.name)
    if isinstance(node, Num):
        return node.raw
    if isinstance(node, Str):
        return rf"\text{{{node.value}}}"
    if isinstance(node, Call) and isinstance(node.head, Sym) and node.head.name == "Subscript":
        return _subscript_latex(node)
    if isinstance(node, Call) and (text := _index_text(node, _ast_to_simple_latex)) is not None:
        return text
    accent = {"OverHat": "hat", "OverBar": "bar", "OverTilde": "tilde"}.get(node.head.name if isinstance(node, Call) and isinstance(node.head, Sym) else "")
    if accent and len(node.args) == 1:
        return rf"\{accent}{{{_ast_to_simple_latex(node.args[0])}}}"
    return str(node)


def _wl_text(node: Any) -> str:
    """An AST as code again, for a message."""
    signs = {"Unequal": "!=", "Equal": "==", "Less": "<", "LessEqual": "<=", "Greater": ">", "GreaterEqual": ">=", "And": "&&", "Or": "||", "Rule": "->", "Plus": "+", "Times": "*",
             "Power": "^", "Divide": "/"}
    if isinstance(node, Sym):
        return re.sub(r"^WL_(\w)(\w*)$", lambda m: rf"\[{m.group(1).upper()}{m.group(2)}]", node.name)
    if isinstance(node, Num):
        return node.raw
    if isinstance(node, Str):
        return f'"{node.value}"'
    if isinstance(node, Lst):
        return "{" + ", ".join(map(_wl_text, node.items)) + "}"
    if isinstance(node.head, Sym) and node.head.name in signs and len(node.args) > 1:
        inner = [f"({_wl_text(a)})" if isinstance(a, Call) and isinstance(a.head, Sym) and a.head.name in signs else _wl_text(a) for a in node.args]
        return f" {signs[node.head.name]} ".join(inner)
    return f"{_wl_text(node.head)}[{', '.join(map(_wl_text, node.args))}]"


def _ast_to_simple_display(node: Any) -> str:
    if isinstance(node, Sym):
        return _ident_to_display(node.name)
    if isinstance(node, Num):
        return node.raw
    if isinstance(node, Str):
        return node.value
    if isinstance(node, Call) and isinstance(node.head, Sym) and node.head.name == "Subscript":
        return _subscript_display(node)
    if isinstance(node, Call) and (text := _index_text(node, _ast_to_simple_display)) is not None:
        return text
    if isinstance(node, Call) and isinstance(node.head, Sym) and node.head.name in ("OverHat", "OverBar", "OverTilde") and len(node.args) == 1:
        return _ast_to_simple_display(node.args[0]) + node.head.name[4:].lower()
    return str(node)


@dataclass
class Rule:
    lhs: Any  # Sym or Subscript Call
    params: Tuple[str, ...]  # empty for non-function rules
    rhs: Any
    index: Tuple[str, ...] = ()  # The indices that a definition of an indexed quantity holds for all of: t for Subscript[G, t_].


_MARKED_INDEX = re.compile(r"((?:\\\[\w+\]|[A-Za-z0-9$])+)_(?=\s*[,\]])")


def parse_rule_ast(code: str) -> Optional[Rule]:
    lhs_code, arrow, rhs_code = code.partition(":>")
    if arrow and lhs_code.lstrip().startswith("Subscript[") and _MARKED_INDEX.search(lhs_code):
        marked = tuple(dict.fromkeys(parse_wl(m).name for m in _MARKED_INDEX.findall(lhs_code)))
        rule = parse_rule_ast(_MARKED_INDEX.sub(r"\1", lhs_code) + arrow + rhs_code)
        return replace(rule, index=marked) if rule is not None else None
    ast = parse_wl(code)
    if isinstance(ast, Call) and isinstance(ast.head, Sym) and ast.head.name in ("RuleDelayed", "Rule") and len(ast.args) == 2:
        lhs, rhs = ast.args
        if isinstance(rhs, Call) and isinstance(rhs.head, Sym) and rhs.head.name == "Function" and len(rhs.args) == 2 and isinstance(rhs.args[0], Lst):
            # A parameter written with an index, as q_theta in F[q_theta], is one name, so a letter not used here stands for it.
            used = _letters(rhs) | _letters(lhs)
            unused = [n for n in ("WL_phi", "WL_chi", "WL_eta", "WL_zeta", "WL_xi", "WL_nu") if n not in used]
            params: List[str] = []
            body = rhs.args[1]
            for p in rhs.args[0].items:
                if isinstance(p, Sym):
                    params.append(p.name)
                elif _is_subscript(p) and unused:
                    params.append(unused.pop(0))
                    body = _replace_part(body, p, Sym(params[-1]))
            return Rule(lhs=lhs, params=tuple(params), rhs=body)
        return Rule(lhs=lhs, params=(), rhs=rhs)
    return None


def _apply_rules_once(node: Any, rules: Sequence[Rule]) -> Any:
    if isinstance(node, Call):
        # First check if Call itself matches a parameterized rule: f[a, b]
        if isinstance(node.head, Sym):
            for r in rules:
                if r.params and isinstance(r.lhs, Sym) and r.lhs.name == node.head.name and len(r.params) == len(node.args):
                    new_args = tuple(_apply_rules_once(a, rules) for a in node.args)
                    return _replace_ast(r.rhs, dict(zip(r.params, new_args)))
        elif isinstance(node.head, Call):
            for r in rules:
                if r.params and r.lhs == node.head and len(r.params) == len(node.args):
                    new_args = tuple(_apply_rules_once(a, rules) for a in node.args)
                    return _replace_ast(r.rhs, dict(zip(r.params, new_args)))
        # A name written with more than a letter, as Subscript[k, 0] or Superscript[A, i]
        if isinstance(node.head, Sym) and node.head.name in ("Subscript", "Superscript", "OverBar", "OverHat", "OverTilde"):
            for r in rules:
                if not r.params and isinstance(r.lhs, Call) and r.lhs == node:
                    return r.rhs
        return Call(_apply_rules_once(node.head, rules), tuple(_apply_rules_once(a, rules) for a in node.args))
    if isinstance(node, Sym):
        for r in rules:
            if not r.params and isinstance(r.lhs, Sym) and r.lhs.name == node.name:
                return r.rhs
        return node
    if isinstance(node, Lst):
        return Lst(tuple(_apply_rules_once(i, rules) for i in node.items))
    return node


def substitute_ast(node: Any, rules: Sequence[Rule]) -> Any:
    if not rules:
        return node
    cur = node
    for _ in range(max(len(rules), 1)):
        nxt = _apply_rules_once(cur, rules)
        if nxt == cur:
            break
        cur = nxt
    return cur


def says_nothing(rule: Rule) -> bool:
    """True for f(x) = f or f(x) = f(x), where a name only stands for itself."""
    return rule.rhs == rule.lhs or bool(rule.params) and rule.rhs == Call(rule.lhs, tuple(Sym(p) for p in rule.params))


def rules_are_circular(rules: Sequence[Rule]) -> bool:
    if not rules:
        return False
    for r in rules:
        # Substitute RHS up to len(rules) times (including through other rules)
        cur = r.rhs
        for _ in range(len(rules) + 1):
            nxt = _apply_rules_once(cur, rules)
            if nxt == cur:
                break
            cur = nxt
        if isinstance(r.lhs, Sym):
            if _ast_contains_sym(cur, r.lhs.name):
                return True
        elif isinstance(r.lhs, Call):
            if _ast_contains_node(cur, r.lhs):
                return True
    return False


# --- Definitions of indexed quantities ---

_BINDERS = {"Sum", "Product", "Integrate", "NSum", "NProduct", "NIntegrate", "Table", "Function", "ForAll", "Exists", "Limit"}
_COUNTERS = ("j", "i", "k", "l", "m", "n", "s", "u", "v", "w")


def _is_subscript(node: Any) -> bool:
    return isinstance(node, Call) and isinstance(node.head, Sym) and node.head.name == "Subscript" and len(node.args) >= 2


def _parts_of(node: Any) -> Tuple[Any, ...]:
    return (node.head, *node.args) if isinstance(node, Call) else node.items if isinstance(node, Lst) else ()


def _letters(node: Any, inside: bool = True) -> Set[str]:
    """The paper's names in an AST. Without inside, those that stand in a Subscript only are left out."""
    if isinstance(node, Sym):
        return set() if node.name in BUILTIN_FUNCS or node.name in DOMAIN_NAMES else {node.name}
    if not inside and _is_subscript(node):
        return set()
    return set().union(*(_letters(p, inside) for p in _parts_of(node)))


def _subscripts(node: Any) -> List[Call]:
    """The indexed names in an AST, outer ones first, each once."""
    out: Dict[Call, None] = {}

    def walk(n: Any) -> None:
        if _is_subscript(n):
            out[n] = None
        for p in _parts_of(n):
            walk(p)

    walk(node)
    return list(out)


def _bound_here(node: Any) -> Set[str]:
    """The names that a sum, an integral or a function runs over, itself and not in its parts."""
    if not (isinstance(node, Call) and isinstance(node.head, Sym) and node.head.name in _BINDERS and len(node.args) >= 2):
        return set()
    h = node.head.name
    if h in ("Function", "ForAll", "Exists"):
        return _letters(node.args[0])
    if h == "Limit":
        return _letters(node.args[1].args[0]) if isinstance(node.args[1], Call) and node.args[1].args else set()
    return {a.items[0].name for a in node.args[1:] if isinstance(a, Lst) and a.items and isinstance(a.items[0], Sym)}


def _bound_in(node: Any) -> Set[str]:
    return _bound_here(node).union(*(_bound_in(p) for p in _parts_of(node)))


def _tidy_index(node: Any) -> Any:
    """A whole-number combination in one form, so that t + 1 + 1 is the index t + 2. Anything else is left as it is."""
    def read(n: Any) -> Optional[Dict[Any, int]]:
        if isinstance(n, Num) and n.raw.lstrip("-").isdigit():
            return {None: int(n.raw)}
        if isinstance(n, Call) and isinstance(n.head, Sym):
            parts = [read(a) for a in n.args]
            if any(p is None for p in parts):
                return None
            signs = {"Plus": [1] * len(parts), "Subtract": [1, -1], "Minus": [-1]}.get(n.head.name)
            if signs is not None and len(signs) == len(parts):
                total: Dict[Any, int] = {}
                for sign, part in zip(signs, parts):
                    for key, c in part.items():
                        total[key] = total.get(key, 0) + sign * c
                return total
            if n.head.name == "Times":
                total = {None: 1}
                for part in parts:
                    a, b = (total, part) if set(part) <= {None} else (part, total)
                    if not set(b) <= {None}:
                        return None
                    total = {key: c * b.get(None, 0) for key, c in a.items()}
                return total
            return None
        return {n: 1} if isinstance(n, Sym) else None

    got = read(node)
    if got is None:
        return node

    names = sorted((k for k, c in got.items() if k is not None and c), key=lambda k: k.name)
    terms = [k if got[k] == 1 else Call(Sym("Times"), (Num(str(got[k])), k)) for k in names]
    if got.get(None, 0) or not terms:
        terms.append(Num(str(got.get(None, 0))))
    return terms[0] if len(terms) == 1 else Call(Sym("Plus"), tuple(terms))


def _tidy_indices(node: Any) -> Any:
    if isinstance(node, Call):
        if _is_subscript(node):
            return Call(node.head, (_tidy_indices(node.args[0]), *(_tidy_index(_tidy_indices(a)) for a in node.args[1:])))
        return Call(_tidy_indices(node.head), tuple(_tidy_indices(a) for a in node.args))
    return Lst(tuple(_tidy_indices(i) for i in node.items)) if isinstance(node, Lst) else node


def expand_indexed(rules: Sequence[Rule], given: Sequence[Any], others: Sequence[Any]) -> List[Rule]:
    """The definitions with each one of an indexed quantity, which holds for every index, written out for each index that the
    definitions, the context and the steps name. As quodIndexed in check.wl, which says what counts as an index."""
    general = [r for r in rules if r.index]
    if not general:
        return list(rules)
    fixed = [replace(r, index=()) for r in rules]
    asts = [r.lhs for r in rules] + [r.rhs for r in rules] + list(given) + list(others)
    loose = set().union(*(_letters(a, inside=False) for a in asts), *(r.index for r in general))
    counted = set().union(*(_bound_in(a) for a in asts))
    taken_names = set().union(*(_letters(a) for a in asts))
    unused = [c for c in _COUNTERS if c not in taken_names] + [f"{c}{k}" for k in range(1, 6) for c in _COUNTERS]

    def find(name: Call) -> Optional[Tuple[Rule, Dict[str, Any]]]:
        for r in general:
            if len(r.lhs.args) == len(name.args):
                binds: Dict[str, Any] = {}
                for form, arg in zip(r.lhs.args, name.args):
                    if form is not r.lhs.args[0] and isinstance(form, Sym) and form.name in r.index:
                        if binds.setdefault(form.name, arg) != arg:
                            break
                    elif form != arg:
                        break
                else:
                    return r, binds
        return None

    def counts_as(arg: Any) -> bool:
        def plain(n: Any) -> bool:
            return not isinstance(n, (Str, Lst)) and all(plain(p) for p in _parts_of(n))
        return plain(arg) and _letters(arg, inside=False) <= loose

    def renamed(node: Any, taken: Set[str]) -> Any:
        clash = sorted(_bound_here(node) & taken)
        if clash:
            node = _replace_ast(node, {c: Sym(unused.pop(0)) for c in clash})
        if isinstance(node, Call):
            return Call(renamed(node.head, taken), tuple(renamed(a, taken) for a in node.args))
        return Lst(tuple(renamed(i, taken) for i in node.items)) if isinstance(node, Lst) else node

    leads = {id(r): {id(f[0]) for f in map(find, _subscripts(r.rhs)) if f} for r in general}

    def returns(r: Rule) -> bool:
        seen, new = set(), set(leads[id(r)])
        while new:
            seen |= new
            new = set().union(*(leads[i] for i in new)) - seen
        return id(r) in seen

    recursive = {id(r) for r in general if returns(r)}
    done = {r.lhs for r in fixed if _is_subscript(r.lhs)}
    for g in given:
        for part in (g.args if isinstance(g, Call) and g.head == Sym("And") else (g,)):
            if isinstance(part, Call) and part.head == Sym("Equal"):
                done |= {a for a in part.args if _is_subscript(a)}
    queue = [(n, 0) for a in list(given) + list(others) for n in _subscripts(a)] + [(n, 1) for r in rules for n in _subscripts(r.rhs)]
    extra: List[Rule] = []
    while queue and len(extra) < 200 and unused:
        name, level = queue.pop(0)
        if name in done:
            continue
        done.add(name)
        found = find(name)
        if found is None or not all(counts_as(a) for a in found[1].values()):
            continue
        rule, binds = found
        used = set().union(*(_letters(a) for a in binds.values()))
        if id(rule) in recursive and (used & counted or level > (3 if used else 12)):
            continue
        # A parameter of the definition is bound by it as the names of a Function are.
        body = rule.rhs
        params = rule.params
        clash = [p for p in params if p in used | set(rule.index)]
        if clash:
            new = {p: unused.pop(0) for p in clash}
            body, params = _replace_ast(body, {p: Sym(q) for p, q in new.items()}), tuple(new.get(p, p) for p in params)
        body = _tidy_indices(_replace_ast(renamed(body, used | set(rule.index)), binds))
        if id(rule) in recursive and not used and _breaks(body):
            continue
        extra.append(Rule(lhs=name, params=params, rhs=body))
        queue += [(n, level + 1) for n in _subscripts(body)]
    if rules_are_circular(fixed + extra) and not rules_are_circular(fixed):
        return fixed
    return fixed + extra


def _breaks(node: Any) -> bool:
    """Whether a value divides by zero, as a[0] = a[-1]/0 does."""
    if isinstance(node, Call) and isinstance(node.head, Sym) and node.head.name in ("Divide", "Power") and len(node.args) == 2:
        under = _tidy_index(node.args[1] if node.head.name == "Divide" else node.args[0])
        if under == Num("0") and (node.head.name == "Divide" or not isinstance(node.args[1], Num) or node.args[1].raw.startswith("-")):
            return True
    return any(_breaks(p) for p in _parts_of(node))


# --- Context for building SymPy expressions ---

class _WLLatexPrinter(LatexPrinter):
    function_names: Dict[str, str] = {}  # How functions with a subscript, as f_1(x), are written.

    def _hprint_Function(self, func: str) -> str:
        if func.startswith("WL_"):
            return _ident_to_latex(func)
        m = re.fullmatch(r"cap([A-Z])", func)
        if m:
            return m.group(1)
        return super()._hprint_Function(func)

    def _print_Function(self, expr: Any, exp: Any = None) -> str:
        fname = expr.func.__name__
        args = expr.args
        if fname == "ConjugateTranspose" and len(args) == 1:
            inner = self._print(args[0])
            if isinstance(args[0], (sp.Add, sp.Mul)) or getattr(getattr(args[0], "func", None), "__name__", "") in ("Dot", "NonCommutativeMultiply"):
                inner = rf"\left({inner}\right)"
            res = rf"{inner}^{{\dagger}}"
        elif fname == "Transpose" and len(args) == 1:
            inner = self._print(args[0])
            if isinstance(args[0], (sp.Add, sp.Mul)) or getattr(getattr(args[0], "func", None), "__name__", "") in ("Dot", "NonCommutativeMultiply"):
                inner = rf"\left({inner}\right)"
            res = rf"{inner}^{{T}}"
        elif fname == "Inverse" and len(args) == 1:
            inner = self._print(args[0])
            if isinstance(args[0], (sp.Add, sp.Mul)) or getattr(getattr(args[0], "func", None), "__name__", "") in ("Dot", "NonCommutativeMultiply"):
                inner = rf"\left({inner}\right)"
            res = rf"{inner}^{{-1}}"
        elif fname == "PseudoInverse" and len(args) == 1:
            inner = self._print(args[0])
            res = rf"\left({inner}\right)^{{+}}"
        elif fname == "Tr" and len(args) == 1:
            res = rf"\operatorname{{Tr}}\!\left({self._print(args[0])}\right)"
        elif fname == "Det" and len(args) == 1:
            res = rf"\det\!\left({self._print(args[0])}\right)"
        elif fname == "MatrixExp" and len(args) == 1:
            res = rf"\exp\!\left({self._print(args[0])}\right)"
        elif fname == "MatrixLog" and len(args) == 1:
            res = rf"\log\!\left({self._print(args[0])}\right)"
        elif fname == "MatrixPower" and len(args) == 2:
            res = rf"{self._print(args[0])}^{{{self._print(args[1])}}}"
        elif fname == "IdentityMatrix" and len(args) == 1:
            res = rf"I_{{{self._print(args[0])}}}"
        elif fname == "Dot" and args:
            res = r" \cdot ".join(self._print(a) for a in args)
        elif fname == "NonCommutativeMultiply" and args:
            res = r" \, ".join(
                rf"\left({self._print(a)}\right)" if isinstance(a, sp.Add) else self._print(a)
                for a in args
            )
        elif fname == "Commutator" and len(args) == 2:
            res = rf"\left[{self._print(args[0])}, {self._print(args[1])}\right]"
        elif fname == "Anticommutator" and len(args) == 2:
            res = rf"\left\{{{self._print(args[0])}, {self._print(args[1])}\right\}}"
        elif fname == "KroneckerProduct" and len(args) == 2:
            res = rf"{self._print(args[0])} \otimes {self._print(args[1])}"
        elif fname in ("Expectation", "Probability", "Variance", "Covariance") and args:
            sign = {"Expectation": r"\mathbb{E}", "Probability": r"\Pr", "Variance": r"\operatorname{Var}", "Covariance": r"\operatorname{Cov}"}[fname]
            res = rf"{sign}\left({', '.join(self._print(a) for a in args)}\right)"
        elif fname in ("Independent", "RandomQuantity") and args:
            res = rf"\text{{{fname}}}\left({', '.join(self._print(a) for a in args)}\right)"
        elif fname in ("Alternatives", "Conditioned") and len(args) == 2:
            res = rf"{self._print(args[0])} \mid {self._print(args[1])}"
        elif fname == "Distributed" and len(args) == 2:
            res = rf"{self._print(args[0])} \sim {self._print(args[1])}"
        elif fname in self.function_names and args:
            res = rf"{self.function_names[fname]}{{\left({', '.join(self._print(a) for a in args)} \right)}}"
        elif fname.startswith("__rsub_") and args:
            # x[i] read as a function of its index.
            res = rf"{_ident_to_latex(fname[7:-2])}_{{{', '.join(self._print(a) for a in args)}}}"
        else:
            return super()._print_Function(expr, exp=exp)
        if exp is not None:
            exp_tex = exp if isinstance(exp, str) else self._print(exp)
            return rf"\left({res}\right)^{{{exp_tex}}}"
        return res


def _each(fn: Any, value: Any) -> Any:
    """A function of numbers applied to a list or matrix takes each entry, as in Wolfram."""
    if isinstance(value, list):
        return [_each(fn, v) for v in value]
    return value.applyfunc(fn) if isinstance(value, sp.MatrixBase) else fn(value)


def _combined(values: Sequence[Any], evaluate: bool, times: bool) -> Any:
    """A sum of lists of one length, or a list times numbers. Products of two lists, or a list plus a number, are hardly meant entry
    by entry, though Wolfram takes them so."""
    lists = [v for v in values if isinstance(v, list)]
    if times:
        if len(lists) > 1 or any(isinstance(v, sp.MatrixBase) for v in values):
            raise WLParseError("Two lists are multiplied here without saying how. Write Dot for a scalar product.")
        rest = [v for v in values if not isinstance(v, list)]
        return _each(lambda x: sp.Mul(*rest, x, evaluate=evaluate), lists[0])
    if len(lists) != len(values) or len({len(v) for v in lists}) != 1:
        raise WLParseError("A list is added here to a number or to a list of another length.")
    return [_combined(vs, evaluate, False) if any(isinstance(v, list) for v in vs) else sp.Add(*vs, evaluate=evaluate) for vs in zip(*lists)]


def _dot(a: Any, b: Any) -> Any:
    """The product of two vectors or matrices, a vector being a list."""
    if isinstance(a, list) and isinstance(b, list):
        if len(a) != len(b) or any(isinstance(x, (list, sp.MatrixBase)) for x in a + b):
            raise WLParseError("The two lists in a scalar product have different lengths.")
        return sp.Add(*(x * y for x, y in zip(a, b)))
    if isinstance(a, list):
        return list(sp.Matrix([a]) * b)
    if isinstance(b, list):
        return list(a * sp.Matrix(b))
    return a * b


class WLContext:
    def __init__(self, assumptions: Optional[Dict[str, Dict[str, Any]]] = None):
        self.symbols: Dict[str, sp.Symbol] = {}
        self.symbol_assumptions: Dict[str, Dict[str, Any]] = dict(assumptions or {})
        self.latex_names: Dict[str, str] = {}
        self.display_names: Dict[str, str] = {}
        self.subscript_map: Dict[Tuple[str, ...], str] = {}
        self.reverse_subscripts: Dict[str, str] = {}
        self.transform_symbols: Dict[Tuple[str, ...], sp.Symbol] = {}
        self.running_sub_bases: Set[str] = set()
        self.inert_funcs: Set[str] = set()

    def register_running_subscripts(self, asts: Iterable[Any]) -> None:
        all_subs: List[Call] = []
        loose_syms: Set[str] = set()

        def walk(node: Any, inside_sub: bool = False) -> None:
            if isinstance(node, Sym):
                if not inside_sub and node.name not in BUILTIN_FUNCS and node.name not in DOMAIN_NAMES:
                    loose_syms.add(node.name)
            elif isinstance(node, Call):
                if isinstance(node.head, Sym) and node.head.name == "Subscript":
                    all_subs.append(node)
                    return
                walk(node.head, inside_sub)
                for a in node.args:
                    walk(a, inside_sub)
            elif isinstance(node, Lst):
                for i in node.items:
                    walk(i, inside_sub)

        for a in asts:
            walk(a)
        for sub in all_subs:
            if len(sub.args) >= 2 and isinstance(sub.args[0], Sym):
                for idx in sub.args[1:]:
                    if _letters(idx) & loose_syms:
                        self.running_sub_bases.add(sub.args[0].name)

    def get_symbol(self, name: str, latex: Optional[str] = None, display: Optional[str] = None, extra_assump: Optional[Dict[str, Any]] = None) -> sp.Symbol:
        if name in self.symbols and not extra_assump:
            return self.symbols[name]
        props = dict(self.symbol_assumptions.get(name, {}))
        if extra_assump:
            props.update(extra_assump)
        sym = sp.Symbol(name, **props) if props else sp.Symbol(name)
        if not extra_assump:
            self.symbols[name] = sym
        self.latex_names.setdefault(name, latex if latex is not None else _ident_to_latex(name))
        self.display_names.setdefault(name, display if display is not None else _ident_to_display(name))
        return sym

    def get_subscript_symbol(self, node: Call) -> sp.Symbol:
        key = _extract_subscript_key(node)
        if key not in self.subscript_map:
            internal = f"__sub_{len(self.subscript_map)}__"
            self.subscript_map[key] = internal
            raw_parts = ", ".join(
                a.value if isinstance(a, Str) else _ast_to_simple_display(a) for a in node.args
            )
            self.reverse_subscripts[internal] = f"Subscript[{raw_parts}]"
            self.latex_names[internal] = _subscript_latex(node)
            self.display_names[internal] = _subscript_display(node)
        return self.get_symbol(self.subscript_map[key])

    def normalize_subscript_key(self, node: Any) -> Any:
        """Replace atomic Subscript nodes in AST with internal Sym nodes so rules/derivs treat them cleanly."""
        if isinstance(node, Call):
            if isinstance(node.head, Sym) and node.head.name == "Subscript" and node.args:
                if isinstance(node.args[0], Sym) and node.args[0].name in self.running_sub_bases:
                    return Call(node.head, tuple(self.normalize_subscript_key(a) for a in node.args))
                sym = self.get_subscript_symbol(node)
                return Sym(sym.name, latex=self.latex_names[sym.name], display=self.display_names[sym.name])
            return Call(
                self.normalize_subscript_key(node.head),
                tuple(self.normalize_subscript_key(a) for a in node.args),
            )
        if isinstance(node, Lst):
            return Lst(tuple(self.normalize_subscript_key(i) for i in node.items))
        return node

    def rebuild_symbols_with_assumptions(self, assump_map: Dict[str, Dict[str, Any]]) -> None:
        self.symbol_assumptions = dict(assump_map)
        self.symbols.clear()

    def format_latex(self, expr: Any) -> str:
        if expr is None:
            return ""
        try:
            symbol_names = {sym: tex for name, sym in self.symbols.items() if (tex := self.latex_names.get(name))}
            # Also include transform symbols and any free symbols in expr
            if hasattr(expr, "free_symbols"):
                for s in expr.free_symbols:
                    if s not in symbol_names:
                        tex = self.latex_names.get(s.name)
                        if tex:
                            symbol_names[s] = tex
                        elif s.name.startswith("WL_") or re.fullmatch(r"cap[A-Z]", s.name):
                            symbol_names[s] = _ident_to_latex(s.name)
            printer = _WLLatexPrinter({"symbol_names": symbol_names})
            printer.function_names = {name: tex for name, tex in self.latex_names.items() if name.startswith("__sub_")}
            if isinstance(expr, sp.Equality):
                out = f"{printer.doprint(expr.lhs)} = {printer.doprint(expr.rhs)}"
            else:
                out = printer.doprint(expr)
        except Exception:
            out = str(expr)
        # Normalize LaTeX for Quod's PageMath and test consistency
        out = out.replace(r"\ge ", r"\geq ").replace(r"\le ", r"\leq ").replace(r"\ne ", r"\neq ")
        out = re.sub(r"\\ge(?![a-zA-Z])", r"\\geq", out)
        out = re.sub(r"\\le(?![a-zA-Z])", r"\\leq", out)
        out = re.sub(r"\\ne(?![a-zA-Z])", r"\\neq", out)
        out = out.replace(r"\operatorname{re}", r"\operatorname{Re}").replace(r"\operatorname{im}", r"\operatorname{Im}")
        return out[:6000]

    def format_display(self, expr: Any) -> str:
        if expr is None:
            return ""
        try:
            text = str(expr)
        except Exception:
            return ""
        # Restore subscripts & WL Greek names in longest-first order
        for internal, orig in sorted(self.reverse_subscripts.items(), key=lambda kv: -len(kv[0])):
            text = text.replace(internal, orig)
        text = re.sub(r"__rsub_(\w+?)__\(([^()]*)\)", r"\1_\2", text)
        text = re.sub(r"\bcap([A-Z])\b", r"\1", text)
        text = re.sub(r"\bWL_([A-Za-z]+)\b", r"\1", text)
        return text[:3000]

    def format_mathtext_label(self, raw_wl: str) -> str:
        try:
            ast = parse_wl(raw_wl)
            ast = self.normalize_subscript_key(ast)
            expr = self.to_sympy(ast, evaluate=False)
            tex = self.format_latex(expr)
            # Clean constructs Matplotlib mathtext struggles with
            tex = tex.replace(r"\left", "").replace(r"\right", "")
            tex = tex.replace(r"\text{", r"\mathrm{")
            tex = re.sub(r"\\operatorname\{([^}]+)\}", r"\\mathrm{\1}", tex)
            return f"${tex}$"
        except Exception:
            s = re.sub(r"\bcap([A-Z])\b", r"\1", raw_wl)
            return s

    def _parse_number(self, node: Num) -> sp.Expr:
        raw = node.raw
        if "*^" in raw:
            mant, exp = raw.split("*^", 1)
            return sp.Rational(mant) * sp.Integer(10) ** int(exp)
        if "e" in raw.lower():
            return sp.Rational(raw)
        if "." in raw:
            return sp.Rational(raw)
        return sp.Integer(raw)

    def _parse_range(self, node: Any, evaluate: bool = True) -> Tuple[Any, ...]:
        if isinstance(node, Lst):
            items = node.items
            if len(items) == 1:
                return (self.to_sympy(items[0], evaluate=evaluate),)
            if len(items) == 2:
                return (self.to_sympy(items[0], evaluate=evaluate), sp.Integer(1), self.to_sympy(items[1], evaluate=evaluate))
            if len(items) == 3:
                return (
                    self.to_sympy(items[0], evaluate=evaluate),
                    self.to_sympy(items[1], evaluate=evaluate),
                    self.to_sympy(items[2], evaluate=evaluate),
                )
            if len(items) == 4:
                return (
                    self.to_sympy(items[0], evaluate=evaluate),
                    self.to_sympy(items[1], evaluate=evaluate),
                    self.to_sympy(items[2], evaluate=evaluate),
                    self.to_sympy(items[3], evaluate=evaluate),
                )
        raise WLParseError("Invalid range specification.")

    def _parse_ranges(self, nodes: Sequence[Any], evaluate: bool) -> List[Any]:
        """Wolfram's first range is the outermost one, SymPy's the innermost."""
        ranges = [self._parse_range(r, evaluate=evaluate) if isinstance(r, Lst) else self.to_sympy(r, evaluate=evaluate) for r in nodes]
        for r in ranges:
            if not (isinstance(r, sp.Symbol) or isinstance(r, tuple) and isinstance(r[0], sp.Symbol)):
                raise WLParseError("Invalid range specification.")
        return ranges[::-1]

    def _refuse_left_out(self, args: Sequence[Any], whole: bool) -> None:
        """Stops at a condition on what a sum, product or integral runs over that would not be used, as in
        Product[f[j], {j, 0, n}, Assumptions -> j != k]: the option is not part of the range. One that the range implies does no harm."""
        ranges = {a.items[0].name: a.items[1:] for a in args[1:] if isinstance(a, Lst) and a.items and isinstance(a.items[0], Sym)}
        asked = [a.args[1] for a in args[1:] if isinstance(a, Call) and a.head in (Sym("Rule"), Sym("RuleDelayed")) and len(a.args) == 2 and a.args[0] == Sym("Assumptions")]
        asked += [a for a in args[1:] if _is_relation(a)]

        def parts(node: Any) -> List[Any]:
            inside = node.items if isinstance(node, Lst) else node.args if isinstance(node, Call) and node.head == Sym("And") else None
            return [node] if inside is None else [p for a in inside for p in parts(a)]

        def implied(node: Any) -> bool:
            if not (isinstance(node, Call) and isinstance(node.head, Sym) and len(node.args) == 2):
                return False
            h = node.head.name
            if h == "Element" and isinstance(node.args[0], Sym) and isinstance(node.args[1], Sym):
                kind = node.args[1].name
                if kind in ("Reals", "Complexes") or whole and kind in ("Integers", "Rationals"):
                    return True
                sign = {"Positive": "Greater", "NonNegative": "GreaterEqual", "Negative": "Less", "NonPositive": "LessEqual"}
                for start, relation in sign.items():
                    if kind == start + "Reals" or whole and kind == start + "Integers":
                        return implied(Call(Sym(relation), (node.args[0], Num("0"))))
                return False
            if h not in ("Less", "LessEqual", "Greater", "GreaterEqual"):
                return False
            names = [v for v in ranges if _ast_contains_sym(node, v)]
            if len(names) != 1 or len(ranges[names[0]]) not in (1, 2):
                return False
            ends = ranges[names[0]] if len(ranges[names[0]]) == 2 else (Num("1"), ranges[names[0]][0])
            low, high = (self.to_sympy(a) for a in node.args)
            gap = high - low if h.startswith("Less") else low - high
            v = self.to_sympy(Sym(names[0]))
            slope = sp.diff(gap, v)
            if slope.has(v):
                return False
            # A range does not run backwards, so a gap that grows along it is smallest where it starts.
            for end in ends[:1] if slope.is_positive else ends[1:] if slope.is_negative else ends:
                at = sp.limit(gap, v, self.to_sympy(end))
                if not (at.is_positive or at is sp.oo or at.is_nonnegative and (h.endswith("Equal") or not whole)):
                    return False
            return True

        for one in (p for a in asked for p in parts(a)):
            if any(_ast_contains_sym(one, v) for v in ranges) and not implied(one):
                said = _wl_text(one)
                raise WLIgnoredCondition(
                    f"The condition {said} is no part of a range, so it would be ignored and every term taken. Write it inside instead, as "
                    f"If[{said}, term, 0] in a sum or an integral and If[{said}, term, 1] in a product.", one)

    def _extract_option(self, args: Sequence[Any], name: str) -> Tuple[List[Any], Optional[Any]]:
        pos_args: List[Any] = []
        found: Optional[Any] = None
        for a in args:
            if isinstance(a, Call) and isinstance(a.head, Sym) and a.head.name in ("Rule", "RuleDelayed") and len(a.args) == 2:
                if isinstance(a.args[0], Sym) and a.args[0].name == name:
                    found = a.args[1]
                    continue
                # Skip other WL options like WorkingPrecision -> 40
                continue
            pos_args.append(a)
        return pos_args, found

    def _fourier_transform(self, expr_ast: Any, t_ast: Any, w_ast: Any, fp_ast: Optional[Any]) -> sp.Expr:
        a_val, b_val = sp.Integer(0), sp.Integer(1)
        if fp_ast is not None and isinstance(fp_ast, Lst) and len(fp_ast.items) == 2:
            a_val = self.to_sympy(fp_ast.items[0])
            b_val = self.to_sympy(fp_ast.items[1])
        t_sym = self.to_sympy(t_ast)
        w_sym = self.to_sympy(w_ast)
        pref = sp.sqrt(sp.Abs(b_val) / (2 * sp.pi) ** (1 - a_val))

        def ft_rec(node: Any) -> sp.Expr:
            tname = t_ast.name if isinstance(t_ast, Sym) else str(t_ast)
            if isinstance(node, Call) and isinstance(node.head, Sym):
                h = node.head.name
                if h == "Equal" and len(node.args) == 2:
                    return sp.Eq(ft_rec(node.args[0]), ft_rec(node.args[1]))
                if h == "Plus":
                    return sum((ft_rec(arg) for arg in node.args), sp.Integer(0))
                if h == "Divide" and len(node.args) == 2:
                    num, den = node.args
                    if not _ast_contains_sym(den, tname):
                        return ft_rec(num) / self.to_sympy(den)
                if h == "Times":
                    # Pull out factors independent of t
                    const_parts = []
                    dep_parts = []
                    for arg in node.args:
                        if _ast_contains_sym(arg, tname):
                            dep_parts.append(arg)
                        else:
                            const_parts.append(self.to_sympy(arg))
                    if len(dep_parts) == 1:
                        coeff = sp.Mul(*const_parts) if const_parts else sp.Integer(1)
                        return coeff * ft_rec(dep_parts[0])
                    if len(dep_parts) == 0:
                        return sp.Mul(*const_parts) if const_parts else sp.Integer(1)
                if h == "D" and len(node.args) == 2:
                    target = node.args[0]
                    spec = node.args[1]
                    order = 1
                    var = spec
                    if isinstance(spec, Lst) and len(spec.items) == 2:
                        var = spec.items[0]
                        order = int(self.to_sympy(spec.items[1]))
                    if var == t_ast:
                        return (-sp.I * b_val * w_sym) ** order * ft_rec(target)
                if h not in BUILTIN_FUNCS and len(node.args) == 1 and node.args[0] == t_ast:
                    key = ("FT", h, str(t_sym), str(w_sym))
                    if key not in self.transform_symbols:
                        sym = sp.Symbol(f"__FT_{h}__")
                        self.transform_symbols[key] = sym
                        self.latex_names[sym.name] = rf"\hat{{{_ident_to_latex(h)}}}"
                        self.display_names[sym.name] = f"FT[{h}]"
                    return self.transform_symbols[key]
                # Derivative[n][f][t]
                if isinstance(node.head, Call) and isinstance(node.head.head, Call):
                    pass
            if isinstance(node, Call) and isinstance(node.head, Call) and len(node.args) == 1 and node.args[0] == t_ast:
                inner_h = node.head
                if isinstance(inner_h.head, Sym) and inner_h.head.name == "Derivative" and len(inner_h.args) == 1:
                    order = int(self.to_sympy(inner_h.args[0]))
                    fn = node.head.head
                    if isinstance(fn, Sym):
                        return (-sp.I * b_val * w_sym) ** order * ft_rec(Call(fn, (t_ast,)))
            # Fallback: try direct SymPy FourierTransform for explicit functions
            expr = self.to_sympy(node)
            try:
                if b_val == 1 and a_val == 0:
                    return sp.Integral(expr * sp.exp(sp.I * w_sym * t_sym), (t_sym, -sp.oo, sp.oo)) / sp.sqrt(2 * sp.pi)
                return pref * sp.Integral(expr * sp.exp(sp.I * b_val * w_sym * t_sym), (t_sym, -sp.oo, sp.oo))
            except Exception:
                return sp.Symbol(f"__FT_{abs(hash(str(expr))) % 100000}__")

        # Handle Derivative[n][f][t] in AST where node.head is Call(Call(Sym(Derivative), (n,)), (f,))
        def ft_rec2(node: Any) -> sp.Expr:
            if isinstance(node, Call) and isinstance(node.head, Call) and isinstance(node.head.head, Call):
                outer = node.head.head
                if isinstance(outer.head, Sym) and outer.head.name == "Derivative" and len(node.args) == 1 and node.args[0] == t_ast:
                    order = int(self.to_sympy(outer.args[0]))
                    fn_ast = node.head.args[0]
                    return (-sp.I * b_val * w_sym) ** order * ft_rec2(Call(fn_ast, (t_ast,)))
            return ft_rec(node)

        if isinstance(expr_ast, Call) and isinstance(expr_ast.head, Sym) and expr_ast.head.name == "Equal" and len(expr_ast.args) == 2:
            return sp.Eq(ft_rec2(expr_ast.args[0]), ft_rec2(expr_ast.args[1]))
        if isinstance(expr_ast, Call) and isinstance(expr_ast.head, Sym) and expr_ast.head.name == "Plus":
            return sum((ft_rec2(arg) for arg in expr_ast.args), sp.Integer(0))
        if isinstance(expr_ast, Call) and isinstance(expr_ast.head, Sym) and expr_ast.head.name == "Times":
            tname = t_ast.name if isinstance(t_ast, Sym) else ""
            const_parts = []
            dep_parts = []
            for arg in expr_ast.args:
                if tname and _ast_contains_sym(arg, tname):
                    dep_parts.append(arg)
                else:
                    const_parts.append(self.to_sympy(arg))
            if len(dep_parts) == 1:
                coeff = sp.Mul(*const_parts) if const_parts else sp.Integer(1)
                return coeff * ft_rec2(dep_parts[0])
        if isinstance(expr_ast, Call) and isinstance(expr_ast.head, Sym) and expr_ast.head.name == "Divide" and len(expr_ast.args) == 2:
            tname = t_ast.name if isinstance(t_ast, Sym) else ""
            num, den = expr_ast.args
            if not (tname and _ast_contains_sym(den, tname)):
                return ft_rec2(num) / self.to_sympy(den)
        return ft_rec2(expr_ast)

    def _laplace_transform(self, expr_ast: Any, t_ast: Any, s_ast: Any) -> sp.Expr:
        t_sym = self.to_sympy(t_ast)
        s_sym = self.to_sympy(s_ast)

        def lt_rec(node: Any) -> sp.Expr:
            if isinstance(node, Call) and isinstance(node.head, Sym):
                h = node.head.name
                if h == "Equal" and len(node.args) == 2:
                    return sp.Eq(lt_rec(node.args[0]), lt_rec(node.args[1]))
                if h == "Plus":
                    return sum((lt_rec(arg) for arg in node.args), sp.Integer(0))
                if h == "D" and len(node.args) == 2:
                    spec = node.args[1]
                    order = 1
                    var = spec
                    if isinstance(spec, Lst) and len(spec.items) == 2:
                        var = spec.items[0]
                        order = int(self.to_sympy(spec.items[1]))
                    if var == t_ast:
                        return (s_sym ** order) * lt_rec(node.args[0])
                if h not in BUILTIN_FUNCS and len(node.args) == 1 and node.args[0] == t_ast:
                    key = ("LT", h, str(t_sym), str(s_sym))
                    if key not in self.transform_symbols:
                        sym = sp.Symbol(f"__LT_{h}__")
                        self.transform_symbols[key] = sym
                        self.latex_names[sym.name] = rf"\mathcal{{L}}\{{{_ident_to_latex(h)}\}}"
                        self.display_names[sym.name] = f"LT[{h}]"
                    return self.transform_symbols[key]
            expr = self.to_sympy(node)
            try:
                res = sp.laplace_transform(expr, t_sym, s_sym, noconds=True)
                return res
            except Exception:
                return sp.Integral(expr * sp.exp(-s_sym * t_sym), (t_sym, 0, sp.oo))

        return lt_rec(expr_ast)

    def to_sympy(self, node: Any, evaluate: bool = True) -> Any:
        if isinstance(node, Num):
            return self._parse_number(node)
        if isinstance(node, Str):
            return plain_text(node.value)
        if isinstance(node, Lst):
            items = [self.to_sympy(x, evaluate=evaluate) for x in node.items]
            # Rectangular 2D list of non-lists -> Matrix
            if items and all(isinstance(r, (list, sp.MatrixBase)) for r in items):
                lens = {len(r) for r in items}
                if len(lens) == 1 and next(iter(lens)) > 0:
                    try:
                        return sp.Matrix([list(r) for r in items])
                    except Exception:
                        pass
            return items
        if isinstance(node, Sym):
            name = node.name
            if name == "Pi":
                return sp.pi
            if name == "E":
                return sp.E
            if name == "I":
                return sp.I
            if name == "Infinity":
                return sp.oo
            if name == "ComplexInfinity":
                return sp.zoo
            if name == "GoldenRatio":
                return sp.GoldenRatio
            if name == "EulerGamma":
                return sp.EulerGamma
            if name == "Degree":
                return sp.pi / 180
            if name == "True":
                return sp.true
            if name == "False":
                return sp.false
            if name == "Indeterminate":
                return sp.nan
            return self.get_symbol(name, latex=node.latex or None, display=node.display or None)

        if not isinstance(node, Call):
            raise WLParseError(f"Unexpected AST node: {node!r}")

        # Derivative[n][f][x]
        if isinstance(node.head, Call) and isinstance(node.head.head, Call):
            outer = node.head.head
            if isinstance(outer.head, Sym) and outer.head.name == "Derivative":
                orders = [int(self.to_sympy(a)) for a in outer.args]
                fn_ast = node.head.args[0]
                args = [self.to_sympy(a, evaluate=evaluate) for a in node.args]
                applied = self.to_sympy(Call(fn_ast, node.args), evaluate=evaluate)
                diff_args = []
                for arg, ord_n in zip(args, orders):
                    if ord_n > 0:
                        diff_args.append((arg, ord_n))
                return sp.Derivative(applied, *diff_args).doit() if evaluate else sp.Derivative(applied, *diff_args)

        if not isinstance(node.head, Sym):
            raise WLParseError(f"Unsupported callable head: {node.head!r}")

        h = node.head.name
        args = node.args

        if h in BLOCKED_SYMBOLS:
            raise WLBlockedError(f"Not allowed on this host: {h}. Only computation runs here: no files, processes or network.")

        if h == "Subscript":
            if args and isinstance(args[0], Sym) and args[0].name in self.running_sub_bases:
                f = sp.Function(f"__rsub_{args[0].name}__")
                return f(*[self.to_sympy(a, evaluate=evaluate) for a in args[1:]])
            return self.get_subscript_symbol(node)

        if h in ("Hold", "HoldForm", "Evaluate"):
            if len(args) == 1:
                return self.to_sympy(args[0], evaluate=False if h != "Evaluate" else True)
            return [self.to_sympy(a, evaluate=False) for a in args]

        # Arithmetic
        if h == "Plus":
            vals = [self.to_sympy(a, evaluate=evaluate) for a in args]
            if any(isinstance(v, list) for v in vals):
                return _combined(vals, evaluate, times=False)
            return sp.Add(*vals, evaluate=evaluate)
        if h == "Times":
            vals = [self.to_sympy(a, evaluate=evaluate) for a in args]
            if any(isinstance(v, list) for v in vals):
                return _combined(vals, evaluate, times=True)
            # Handle Matrix multiplication cleanly if any item is Matrix
            if any(isinstance(v, sp.MatrixBase) for v in vals):
                acc = vals[0]
                for v in vals[1:]:
                    acc = acc * v
                return acc
            return sp.Mul(*vals, evaluate=evaluate)
        if h == "Divide":
            a, b = self.to_sympy(args[0], evaluate=evaluate), self.to_sympy(args[1], evaluate=evaluate)
            if isinstance(a, list):
                return _combined([a, 1 / b], evaluate, times=True)
            return a / b
        if h == "Power":
            a, b = self.to_sympy(args[0], evaluate=evaluate), self.to_sympy(args[1], evaluate=evaluate)
            return sp.Pow(a, b, evaluate=evaluate)
        if h == "Sqrt":
            return sp.sqrt(self.to_sympy(args[0], evaluate=evaluate))
        if h == "Exp":
            return sp.exp(self.to_sympy(args[0], evaluate=evaluate))
        if h == "Log":
            if len(args) == 1:
                return sp.log(self.to_sympy(args[0], evaluate=evaluate))
            if len(args) == 2:
                # WL Log[base, x] -> SymPy log(x, base)
                return sp.log(self.to_sympy(args[1], evaluate=evaluate), self.to_sympy(args[0], evaluate=evaluate))
            raise WLParseError("Log takes 1 or 2 arguments.")
        if h == "Log10":
            return sp.log(self.to_sympy(args[0], evaluate=evaluate), 10)
        if h == "Log2":
            return sp.log(self.to_sympy(args[0], evaluate=evaluate), 2)

        # Elementary & complex
        simple_1 = {
            "Abs": sp.Abs, "Sign": sp.sign, "Conjugate": sp.conjugate,
            "Re": sp.re, "Im": sp.im, "Arg": sp.arg,
            "Floor": sp.floor, "Ceiling": sp.ceiling,
            "Round": lambda x: sp.floor(x + sp.Rational(1, 2)),
            "Factorial": sp.factorial, "Sinc": sp.sinc,
            "Sin": sp.sin, "Cos": sp.cos, "Tan": sp.tan, "Cot": sp.cot, "Sec": sp.sec, "Csc": sp.csc,
            "ArcSin": sp.asin, "ArcCos": sp.acos, "ArcCot": sp.acot, "ArcSec": sp.asec, "ArcCsc": sp.acsc,
            "Sinh": sp.sinh, "Cosh": sp.cosh, "Tanh": sp.tanh, "Coth": sp.coth, "Sech": sp.sech, "Csch": sp.csch,
            "ArcSinh": sp.asinh, "ArcCosh": sp.acosh, "ArcTanh": sp.atanh,
            "ArcCoth": sp.acoth, "ArcSech": sp.asech, "ArcCsch": sp.acsch,
            "UnitStep": lambda x: sp.Heaviside(x, 1),
            "HeavisideTheta": lambda x: sp.Heaviside(x, sp.Rational(1, 2)),
            "LogGamma": sp.loggamma, "Erf": sp.erf, "Erfc": sp.erfc, "Erfi": sp.erfi,
            "AiryAi": sp.airyai, "AiryBi": sp.airybi,
            "Zeta": sp.zeta, "EllipticK": sp.elliptic_k, "EllipticE": sp.elliptic_e,
            "LambertW": sp.LambertW, "ProductLog": sp.LambertW,
            "ExpIntegralEi": sp.Ei, "SinIntegral": sp.Si, "CosIntegral": sp.Ci,
            "FresnelS": sp.fresnels, "FresnelC": sp.fresnelc,
        }
        if h in simple_1 and len(args) == 1:
            return _each(simple_1[h], self.to_sympy(args[0], evaluate=evaluate))

        if h == "ArcTan":
            if len(args) == 1:
                return sp.atan(self.to_sympy(args[0], evaluate=evaluate))
            if len(args) == 2:
                # WL ArcTan[x, y] -> SymPy atan2(y, x)
                return sp.atan2(self.to_sympy(args[1], evaluate=evaluate), self.to_sympy(args[0], evaluate=evaluate))
        if h == "Mod" and len(args) == 2:
            return sp.Mod(self.to_sympy(args[0], evaluate=evaluate), self.to_sympy(args[1], evaluate=evaluate))
        if h == "Max":
            return sp.Max(*[self.to_sympy(a, evaluate=evaluate) for a in args])
        if h == "Min":
            return sp.Min(*[self.to_sympy(a, evaluate=evaluate) for a in args])
        if h == "Binomial" and len(args) == 2:
            return sp.binomial(self.to_sympy(args[0], evaluate=evaluate), self.to_sympy(args[1], evaluate=evaluate))
        if h == "Pochhammer" and len(args) == 2:
            return sp.RisingFactorial(self.to_sympy(args[0], evaluate=evaluate), self.to_sympy(args[1], evaluate=evaluate))
        if h == "Gamma":
            if len(args) == 1:
                return sp.gamma(self.to_sympy(args[0], evaluate=evaluate))
            if len(args) == 2:
                return sp.uppergamma(self.to_sympy(args[0], evaluate=evaluate), self.to_sympy(args[1], evaluate=evaluate))
        if h == "Beta" and len(args) == 2:
            return sp.beta(self.to_sympy(args[0], evaluate=evaluate), self.to_sympy(args[1], evaluate=evaluate))
        if h == "PolyGamma":
            return sp.polygamma(*[self.to_sympy(a, evaluate=evaluate) for a in args])
        if h == "DiracDelta":
            return sp.DiracDelta(*[self.to_sympy(a, evaluate=evaluate) for a in args])
        if h == "KroneckerDelta":
            return sp.KroneckerDelta(*[self.to_sympy(a, evaluate=evaluate) for a in args])
        if h == "Apply":
            raise WLParseError("SymPy cannot read a function that is applied to a list of terms, as in Apply[Plus, terms]. Write it as a Sum or a Product where it is one.")
        if h == "Piecewise" and args and isinstance(args[0], Lst):
            pairs = []
            for pair in args[0].items:
                if isinstance(pair, Lst) and len(pair.items) == 2:
                    pairs.append((self.to_sympy(pair.items[0], evaluate=evaluate), self.to_sympy(pair.items[1], evaluate=evaluate)))
            default = self.to_sympy(args[1], evaluate=evaluate) if len(args) > 1 else sp.Integer(0)
            pairs.append((default, True))
            return sp.Piecewise(*pairs)

        simple_2 = {
            "BesselJ": sp.besselj, "BesselY": sp.bessely, "BesselI": sp.besseli, "BesselK": sp.besselk,
            "HankelH1": sp.hankel1, "HankelH2": sp.hankel2,
            "LegendreP": sp.legendre, "HermiteH": sp.hermite, "LaguerreL": sp.laguerre,
            "ChebyshevT": sp.chebyshevt, "ChebyshevU": sp.chebyshevu,
            "PolyLog": sp.polylog, "ExpIntegralE": sp.expint,
        }
        if h in simple_2 and len(args) == 2:
            return simple_2[h](self.to_sympy(args[0], evaluate=evaluate), self.to_sympy(args[1], evaluate=evaluate))
        if h == "LegendreQ" and len(args) == 2:
            return sp.assoc_legendre(self.to_sympy(args[0]), 0, self.to_sympy(args[1]))
        if h == "Hypergeometric2F1" and len(args) == 4:
            return sp.hyper([self.to_sympy(args[0]), self.to_sympy(args[1])], [self.to_sympy(args[2])], self.to_sympy(args[3]))
        if h == "Zeta" and len(args) == 2:
            return sp.zeta(self.to_sympy(args[0]), self.to_sympy(args[1]))
        if h == "EllipticE" and len(args) == 2:
            return sp.elliptic_e(self.to_sympy(args[0]), self.to_sympy(args[1]))
        if h == "Rational" and len(args) == 2:
            return sp.Rational(self.to_sympy(args[0]), self.to_sympy(args[1]))
        if h == "Complex" and len(args) == 2:
            return self.to_sympy(args[0]) + sp.I * self.to_sympy(args[1])

        # Calculus
        if h == "D" and len(args) >= 2:
            expr = self.to_sympy(args[0], evaluate=evaluate)
            diff_specs = []
            for spec in args[1:]:
                if isinstance(spec, Lst) and len(spec.items) == 2:
                    var = self.to_sympy(spec.items[0], evaluate=evaluate)
                    ord_n = self.to_sympy(spec.items[1], evaluate=evaluate)
                    diff_specs.append((var, ord_n))
                else:
                    diff_specs.append(self.to_sympy(spec, evaluate=evaluate))
            return _each(lambda e: sp.diff(e, *diff_specs) if evaluate else sp.Derivative(e, *diff_specs), expr)

        if h in ("Integrate", "NIntegrate", "Sum", "NSum", "Product", "NProduct") and len(args) >= 3:
            self._refuse_left_out(args, whole=h not in ("Integrate", "NIntegrate"))

        if h in ("Integrate", "NIntegrate") and len(args) >= 2:
            pos, _ = self._extract_option(args, "Assumptions")
            body = self.to_sympy(pos[0], evaluate=evaluate)
            ranges = self._parse_ranges(pos[1:], evaluate)
            return sp.Integral(body, *ranges)

        if h in ("Sum", "NSum") and len(args) >= 2:
            pos, _ = self._extract_option(args, "WorkingPrecision")
            body = self.to_sympy(pos[0], evaluate=evaluate)
            ranges = self._parse_ranges(pos[1:], evaluate)
            return sp.Sum(body, *ranges)

        if h in ("Product", "NProduct") and len(args) >= 2:
            pos, _ = self._extract_option(args, "WorkingPrecision")
            body = self.to_sympy(pos[0], evaluate=evaluate)
            ranges = self._parse_ranges(pos[1:], evaluate)
            return sp.Product(body, *ranges)

        if h == "Limit" and len(args) >= 2:
            # "x -> 0" is written like an option, so what may be one starts after it.
            var_ast, pt_ast = _limit_target(args[1])
            _, dir_opt = self._extract_option(args[2:], "Direction")
            expr = self.to_sympy(args[0], evaluate=evaluate)
            var, pt = self.to_sympy(var_ast), self.to_sympy(pt_ast)
            direction = _limit_direction(dir_opt)
            if not evaluate:
                return sp.Limit(expr, var, pt, dir=direction)
            try:
                return sp.limit(expr, var, pt, dir=direction)
            except ValueError:
                # The two sides approach different values, so there is no limit.
                return sp.nan
            except NotImplementedError:
                return sp.Limit(expr, var, pt, dir=direction)

        if h == "Series" and len(args) == 2 and isinstance(args[1], Lst) and len(args[1].items) == 3:
            expr = self.to_sympy(args[0])
            x = self.to_sympy(args[1].items[0])
            x0 = self.to_sympy(args[1].items[1])
            order = int(self.to_sympy(args[1].items[2]))
            return sp.series(expr, x, x0, order + 1).removeO()

        if h == "Normal" and len(args) == 1:
            inner = self.to_sympy(args[0])
            return inner.removeO() if hasattr(inner, "removeO") else inner

        if h == "Residue" and len(args) == 2 and isinstance(args[1], Lst) and len(args[1].items) == 2:
            return sp.residue(self.to_sympy(args[0]), self.to_sympy(args[1].items[0]), self.to_sympy(args[1].items[1]))

        if h == "FourierTransform" and len(args) >= 3:
            pos, fp = self._extract_option(args, "FourierParameters")
            return self._fourier_transform(pos[0], pos[1], pos[2], fp)

        if h == "LaplaceTransform" and len(args) >= 3:
            pos, _ = self._extract_option(args, "Assumptions")
            return self._laplace_transform(pos[0], pos[1], pos[2])

        if h == "InverseLaplaceTransform" and len(args) >= 3:
            return sp.inverse_laplace_transform(self.to_sympy(args[0]), self.to_sympy(args[1]), self.to_sympy(args[2]))

        # Linear algebra / lists / non-commuting operators
        if h == "List":
            return self.to_sympy(Lst(args), evaluate=evaluate)
        if h == "NonCommutativeMultiply":
            vals = [self.to_sympy(a, evaluate=evaluate) for a in args]
            return sp.Function("NonCommutativeMultiply")(*vals)
        if h == "Commutator" and len(args) == 2:
            return sp.Function("Commutator")(self.to_sympy(args[0], evaluate=evaluate), self.to_sympy(args[1], evaluate=evaluate))
        if h == "Anticommutator" and len(args) == 2:
            return sp.Function("Anticommutator")(self.to_sympy(args[0], evaluate=evaluate), self.to_sympy(args[1], evaluate=evaluate))
        if h == "Dot":
            vals = [self.to_sympy(a, evaluate=evaluate) for a in args]
            if not evaluate or not all(isinstance(v, (sp.MatrixBase, list)) for v in vals):
                return sp.Function("Dot")(*vals)
            acc = vals[0]
            for v in vals[1:]:
                acc = _dot(acc, v)
            return acc
        if h == "Det" and len(args) == 1:
            v = self.to_sympy(args[0], evaluate=evaluate)
            if evaluate and isinstance(v, (sp.MatrixBase, list)):
                return sp.Matrix(v).det()
            return sp.Function("Det")(v)
        if h == "Tr" and len(args) == 1:
            v = self.to_sympy(args[0], evaluate=evaluate)
            if evaluate and isinstance(v, (sp.MatrixBase, list)):
                return sp.Matrix(v).trace()
            return sp.Function("Tr")(v)
        if h == "Transpose" and len(args) == 1:
            v = self.to_sympy(args[0], evaluate=evaluate)
            if evaluate and isinstance(v, (sp.MatrixBase, list)):
                return sp.Matrix(v).T
            return sp.Function("Transpose")(v)
        if h == "ConjugateTranspose" and len(args) == 1:
            v = self.to_sympy(args[0], evaluate=evaluate)
            if evaluate and isinstance(v, (sp.MatrixBase, list)):
                return sp.Matrix(v).H
            return sp.Function("ConjugateTranspose")(v)
        if h == "Inverse" and len(args) == 1:
            v = self.to_sympy(args[0], evaluate=evaluate)
            if evaluate and isinstance(v, (sp.MatrixBase, list)):
                return sp.Matrix(v).inv()
            return sp.Function("Inverse")(v)
        if h == "PseudoInverse" and len(args) == 1:
            v = self.to_sympy(args[0], evaluate=evaluate)
            if evaluate and isinstance(v, (sp.MatrixBase, list)):
                return sp.Matrix(v).pinv()
            return sp.Function("PseudoInverse")(v)
        if h == "MatrixExp" and len(args) == 1:
            v = self.to_sympy(args[0], evaluate=evaluate)
            if evaluate and isinstance(v, sp.MatrixBase):
                return v.exp()
            return sp.Function("MatrixExp")(v)
        if h == "MatrixLog" and len(args) == 1:
            v = self.to_sympy(args[0], evaluate=evaluate)
            return sp.Function("MatrixLog")(v)
        if h == "MatrixPower" and len(args) == 2:
            v = self.to_sympy(args[0], evaluate=evaluate)
            k = self.to_sympy(args[1], evaluate=evaluate)
            if evaluate and isinstance(v, sp.MatrixBase) and k.is_integer:
                return v ** int(k)
            return sp.Function("MatrixPower")(v, k)
        if h == "KroneckerProduct" and len(args) == 2:
            a = self.to_sympy(args[0], evaluate=evaluate)
            b = self.to_sympy(args[1], evaluate=evaluate)
            if evaluate and isinstance(a, sp.MatrixBase) and isinstance(b, sp.MatrixBase):
                return sp.kronecker_product(a, b)
            return sp.Function("KroneckerProduct")(a, b)
        if h == "IdentityMatrix" and len(args) == 1:
            n = self.to_sympy(args[0], evaluate=evaluate)
            if evaluate and getattr(n, "is_Integer", False):
                return sp.eye(int(n))
            return sp.Function("IdentityMatrix")(n)
        if h in ("Matrices", "Vectors") and args:
            def _to_basic(val: Any) -> Any:
                if isinstance(val, list):
                    return sp.Tuple(*[_to_basic(x) for x in val])
                return val
            return sp.Function(h)(*[_to_basic(self.to_sympy(a, evaluate=False)) for a in args])
        if h in (
            "HermitianMatrixQ", "UnitaryMatrixQ", "SymmetricMatrixQ", "OrthogonalMatrixQ",
            "PositiveDefiniteMatrixQ", "PositiveSemidefiniteMatrixQ",
            "AntihermitianMatrixQ", "AntisymmetricMatrixQ", "DiagonalMatrixQ",
            "NormalMatrixQ", "InvertibleMatrixQ",
        ) and len(args) == 1:
            return sp.Function(h)(self.to_sympy(args[0], evaluate=evaluate))
        if h == "DiagonalMatrix" and len(args) == 1:
            v = self.to_sympy(args[0], evaluate=evaluate)
            if evaluate and isinstance(v, list):
                return sp.diag(*v)
            return sp.Function("DiagonalMatrix")(v)
        if h == "Eigenvalues" and len(args) == 1:
            v = self.to_sympy(args[0], evaluate=evaluate)
            if evaluate and isinstance(v, (sp.MatrixBase, list)):
                return list(sp.Matrix(v).eigenvals().keys())
            return sp.Function("Eigenvalues")(v)
        if h == "Norm" and len(args) == 1:
            v = self.to_sympy(args[0])
            if isinstance(v, (list, sp.MatrixBase)):
                return sp.Matrix(v).norm()
            return sp.Abs(v)
        if h == "Cross" and len(args) == 2:
            return sp.Matrix(self.to_sympy(args[0])).cross(sp.Matrix(self.to_sympy(args[1])))
        if h == "Total" and len(args) == 1:
            v = self.to_sympy(args[0])
            return sum(v, sp.Integer(0)) if isinstance(v, list) else sum(list(v), sp.Integer(0))
        if h == "SeriesCoefficient" and len(args) == 2 and isinstance(args[1], Lst) and len(args[1].items) == 3:
            x, x0, order = (self.to_sympy(a) for a in args[1].items)
            if not getattr(order, "is_Integer", False) or not isinstance(x, sp.Symbol) or x0 in (sp.oo, -sp.oo):
                raise WLParseError("SeriesCoefficient needs a number for its order here.")
            shifted = sp.Dummy(x.name)
            whole = sp.expand(sp.series(self.to_sympy(args[0]).subs(x, x0 + shifted), shifted, 0, max(int(order) + 1, 1)).removeO())
            return whole.coeff(shifted, int(order))
        if h == "Signature" and len(args) == 1 and isinstance(args[0], Lst):
            return sp.LeviCivita(*[self.to_sympy(a) for a in args[0].items])
        if h == "Grad" and len(args) == 2 and isinstance(args[1], Lst):
            xs = [self.to_sympy(a) for a in args[1].items]
            of = self.to_sympy(args[0])
            if isinstance(of, sp.MatrixBase) or not all(isinstance(x, sp.Symbol) for x in xs):
                raise WLParseError("Grad works here on one function or a list of them.")
            return sp.Matrix([[sp.diff(e, x) for x in xs] for e in of]) if isinstance(of, list) else [sp.diff(of, x) for x in xs]
        if h == "Part" and len(args) >= 2:
            obj = self.to_sympy(args[0])
            idx = [self.to_sympy(a) for a in args[1:]]
            if not isinstance(obj, (list, sp.MatrixBase)) or not all(getattr(ix, "is_Integer", False) and ix > 0 for ix in idx):
                raise WLParseError("An entry of a matrix known only by name can not be worked out here.")
            idx = [int(ix) - 1 for ix in idx]
            for ix in idx:
                obj = obj[ix] if isinstance(obj, list) else obj[ix, :] if len(idx) == 1 else obj[ix]
            return obj

        # Logic & relations
        if h == "Equal" and len(args) == 2:
            return sp.Eq(self.to_sympy(args[0], evaluate=evaluate), self.to_sympy(args[1], evaluate=evaluate))
        if h == "Unequal" and len(args) == 2:
            return sp.Ne(self.to_sympy(args[0], evaluate=evaluate), self.to_sympy(args[1], evaluate=evaluate))
        if h == "Less" and len(args) >= 2:
            parts = [sp.Lt(self.to_sympy(args[i]), self.to_sympy(args[i + 1])) for i in range(len(args) - 1)]
            return parts[0] if len(parts) == 1 else sp.And(*parts)
        if h == "LessEqual" and len(args) >= 2:
            parts = [sp.Le(self.to_sympy(args[i]), self.to_sympy(args[i + 1])) for i in range(len(args) - 1)]
            return parts[0] if len(parts) == 1 else sp.And(*parts)
        if h == "Greater" and len(args) >= 2:
            parts = [sp.Gt(self.to_sympy(args[i]), self.to_sympy(args[i + 1])) for i in range(len(args) - 1)]
            return parts[0] if len(parts) == 1 else sp.And(*parts)
        if h == "GreaterEqual" and len(args) >= 2:
            parts = [sp.Ge(self.to_sympy(args[i]), self.to_sympy(args[i + 1])) for i in range(len(args) - 1)]
            return parts[0] if len(parts) == 1 else sp.And(*parts)
        if h == "And":
            return sp.And(*[self.to_sympy(a, evaluate=evaluate) for a in args])
        if h == "Or":
            return sp.Or(*[self.to_sympy(a, evaluate=evaluate) for a in args])
        if h == "Not" and len(args) == 1:
            return sp.Not(self.to_sympy(args[0], evaluate=evaluate))
        if h == "Implies" and len(args) == 2:
            return sp.Implies(self.to_sympy(args[0]), self.to_sympy(args[1]))
        if h == "Element" and len(args) == 2:
            # Handled specifically in assumption parser; keep symbolic marker otherwise
            return sp.Function("Element")(self.to_sympy(args[0]), self.to_sympy(args[1]))

        # Simplifiers
        simp_map = {
            "Simplify": sp.simplify,
            "FullSimplify": sp.simplify,
            "Expand": sp.expand,
            "Factor": sp.factor,
            "Together": sp.together,
            "Apart": sp.apart,
            "TrigExpand": sp.expand_trig,
            "TrigReduce": sp.trigsimp,
            "TrigSimplify": sp.trigsimp,
            "ComplexExpand": sp.expand_complex,
            "PowerExpand": lambda e: sp.powdenest(e, force=True),
            "Cancel": sp.cancel,
            "N": lambda e: sp.N(e),
        }
        if h in simp_map and len(args) >= 1:
            return simp_map[h](self.to_sympy(args[0]))
        if h == "Collect" and len(args) == 2:
            return sp.collect(self.to_sympy(args[0]), self.to_sympy(args[1]))

        # Uninterpreted user/paper function application (e.g., f[x], \[Chi][\[Omega]])
        self.inert_funcs.add(h)
        fn = sp.Function(h)
        self.latex_names.setdefault(h, _ident_to_latex(h))
        self.display_names.setdefault(h, _ident_to_display(h))
        return fn(*[self.to_sympy(a, evaluate=evaluate) for a in args])


# --- Pure-SymPy Python Code Emitter (Option A) ---

_SYMPY_RESERVED: Set[str] = {
    "E", "I", "N", "O", "Q", "S", "C",
    "pi", "oo", "zoo", "nan", "beta", "gamma", "zeta", "erf", "erfc", "erfi",
    "sin", "cos", "tan", "cot", "sec", "csc",
    "asin", "acos", "atan", "atan2", "acot", "asec", "acsc",
    "sinh", "cosh", "tanh", "coth", "sech", "csch",
    "asinh", "acosh", "atanh", "acoth", "asech", "acsch",
    "exp", "log", "sqrt", "Abs", "sign", "re", "im", "arg", "conjugate",
    "floor", "ceiling", "Mod", "Max", "Min", "Piecewise", "Heaviside",
    "DiracDelta", "KroneckerDelta", "factorial", "binomial", "RisingFactorial",
    "besselj", "bessely", "besseli", "besselk", "hankel1", "hankel2",
    "airyai", "airybi", "legendre", "hermite", "laguerre", "chebyshevt", "chebyshevu",
    "polylog", "elliptic_k", "elliptic_e", "hyper", "LambertW", "Ei", "Si", "Ci",
    "fresnels", "fresnelc", "loggamma", "polygamma", "expint", "sinc",
    "diff", "Derivative", "integrate", "Integral", "summation", "Sum",
    "product", "Product", "limit", "series", "residue", "fourier_transform",
    "laplace_transform", "inverse_laplace_transform", "Function", "Symbol",
    "symbols", "Eq", "Ne", "Lt", "Le", "Gt", "Ge", "And", "Or", "Not", "Implies",
    "simplify", "expand", "factor", "together", "apart", "expand_trig",
    "trigsimp", "expand_complex", "powdenest", "cancel", "collect", "Rational",
    "Matrix", "eye", "diag", "solve", "np", "plt", "sp",
}

_WL_PY_FUNCS: Dict[str, str] = {
    "Sqrt": "sqrt", "Exp": "exp", "Abs": "Abs", "Sign": "sign",
    "Conjugate": "conjugate", "Re": "re", "Im": "im", "Arg": "arg",
    "Floor": "floor", "Ceiling": "ceiling", "Mod": "Mod", "Max": "Max", "Min": "Min",
    "Factorial": "factorial", "Binomial": "binomial", "Pochhammer": "RisingFactorial",
    "Sinc": "sinc",
    "Sin": "sin", "Cos": "cos", "Tan": "tan", "Cot": "cot", "Sec": "sec", "Csc": "csc",
    "ArcSin": "asin", "ArcCos": "acos", "ArcCot": "acot", "ArcSec": "asec", "ArcCsc": "acsc",
    "Sinh": "sinh", "Cosh": "cosh", "Tanh": "tanh", "Coth": "coth", "Sech": "sech", "Csch": "csch",
    "ArcSinh": "asinh", "ArcCosh": "acosh", "ArcTanh": "atanh",
    "ArcCoth": "acoth", "ArcSech": "asech", "ArcCsch": "acsch",
    "LogGamma": "loggamma", "Beta": "beta", "PolyGamma": "polygamma",
    "Erf": "erf", "Erfc": "erfc", "Erfi": "erfi",
    "BesselJ": "besselj", "BesselY": "bessely", "BesselI": "besseli", "BesselK": "besselk",
    "HankelH1": "hankel1", "HankelH2": "hankel2",
    "AiryAi": "airyai", "AiryBi": "airybi",
    "LegendreP": "legendre", "HermiteH": "hermite", "LaguerreL": "laguerre",
    "ChebyshevT": "chebyshevt", "ChebyshevU": "chebyshevu",
    "Zeta": "zeta", "PolyLog": "polylog", "EllipticK": "elliptic_k", "EllipticE": "elliptic_e",
    "LambertW": "LambertW", "ProductLog": "LambertW",
    "ExpIntegralEi": "Ei", "ExpIntegralE": "expint",
    "SinIntegral": "Si", "CosIntegral": "Ci", "FresnelS": "fresnels", "FresnelC": "fresnelc",
    "DiracDelta": "DiracDelta", "KroneckerDelta": "KroneckerDelta",
    "Simplify": "simplify", "FullSimplify": "simplify", "Expand": "expand",
    "Factor": "factor", "Together": "together", "Apart": "apart",
    "TrigExpand": "expand_trig", "TrigReduce": "trigsimp", "TrigSimplify": "trigsimp",
    "ComplexExpand": "expand_complex", "Cancel": "cancel", "Collect": "collect",
}

_WL_PY_CONSTS: Dict[str, str] = {
    "Pi": "pi",
    "E": "E",
    "I": "I",
    "Infinity": "oo",
    "ComplexInfinity": "zoo",
    "GoldenRatio": "GoldenRatio",
    "EulerGamma": "EulerGamma",
    "True": "True",
    "False": "False",
}

_OP_PREC: Dict[str, int] = {
    "Or": 10,
    "And": 20,
    "Not": 25,
    "Rel": 30,
    "Plus": 40,
    "Times": 50,
    "Divide": 50,
    "Unary": 55,
    "Power": 60,
    "Primary": 70,
}


def _clean_ident_part(part: str) -> str:
    if part.startswith("WL_"):
        part = part[3:]
    part = re.sub(r"[^A-Za-z0-9_]", "", part)
    return part or "x"


def _to_safe_py_name(raw_name: str, ctx: WLContext, is_function: bool = False) -> str:
    """Convert an internal WLContext symbol name into a clean Python identifier."""
    if raw_name in ctx.reverse_subscripts:
        # Subscript[omega, 0] -> omega_0, Subscript[k, E] -> k_E
        inner = ctx.reverse_subscripts[raw_name]
        if inner.startswith("Subscript[") and inner.endswith("]"):
            parts = [p.strip() for p in inner[len("Subscript[") : -1].split(",")]
            cleaned = "_".join(_clean_ident_part(p) for p in parts if p)
            name = cleaned or "sub"
        else:
            name = _clean_ident_part(inner)
    elif raw_name.startswith("WL_"):
        name = _clean_ident_part(raw_name[3:])
    elif re.fullmatch(r"cap([A-Z])", raw_name):
        name = raw_name[3:]
    elif raw_name.startswith("__FT_") and raw_name.endswith("__"):
        inner = raw_name[len("__FT_") : -2]
        name = f"FT_{_clean_ident_part(inner)}"
    elif raw_name.startswith("__LT_") and raw_name.endswith("__"):
        inner = raw_name[len("__LT_") : -2]
        name = f"LT_{_clean_ident_part(inner)}"
    else:
        name = _clean_ident_part(raw_name)

    if name[0].isdigit():
        name = "v_" + name
    if keyword.iskeyword(name):
        name = name + "_"
    return name


def _collect_ast_symbols(node: Any, ctx: WLContext, defined_funcs: Set[str]) -> Set[str]:
    """Collect raw WLContext symbol names used as variables/atoms in an AST (excluding built-ins & function heads)."""
    out: Set[str] = set()

    def walk(n: Any, bound: Set[str]) -> None:
        if isinstance(n, Sym):
            if (
                n.name not in BUILTIN_FUNCS
                and n.name not in DOMAIN_NAMES
                and n.name not in bound
                and n.name not in defined_funcs
            ):
                out.add(n.name)
        elif isinstance(n, Call):
            if isinstance(n.head, Sym):
                h = n.head.name
                if h == "Function" and len(n.args) == 2 and isinstance(n.args[0], Lst):
                    new_bound = set(bound) | {p.name for p in n.args[0].items if isinstance(p, Sym)}
                    walk(n.args[1], new_bound)
                    return
                if h in ("Integrate", "NIntegrate", "Sum", "NSum", "Product", "NProduct"):
                    extra_bound = set(bound)
                    for r in n.args[1:]:
                        if isinstance(r, Lst) and r.items:
                            if isinstance(r.items[0], Sym):
                                extra_bound.add(r.items[0].name)
                            for bound_arg in r.items[1:]:
                                walk(bound_arg, bound)
                    walk(n.args[0], extra_bound)
                    return
                if h in ("FourierTransform", "LaplaceTransform") and len(n.args) >= 3:
                    # Record frequency/Laplace variable & transform symbol
                    if isinstance(n.args[2], Sym):
                        walk(n.args[2], bound)
                    return
                if h == "Subscript":
                    if n.args and isinstance(n.args[0], Sym) and n.args[0].name in ctx.running_sub_bases:
                        for a in n.args[1:]:
                            walk(a, bound)
                    return
                if h == "D":
                    walk(n.args[0], bound)
                    for spec in n.args[1:]:
                        if isinstance(spec, Lst) and spec.items:
                            walk(spec.items[0], bound)
                        else:
                            walk(spec, bound)
                    return
                if h == "Element":
                    return
                if h not in BUILTIN_FUNCS:
                    # Uninterpreted function head: do not add to scalar symbols
                    for a in n.args:
                        walk(a, bound)
                    return
            else:
                walk(n.head, bound)
            for a in n.args:
                walk(a, bound)
        elif isinstance(n, Lst):
            for item in n.items:
                walk(item, bound)

    walk(node, set())
    return out


def plain_text(value: str) -> str:
    """Text that stands in a formula, if it is a plain name. SymPy runs text that one of its functions is given as Python code, so no other
    text may reach it, neither here nor in a script that someone runs."""
    if not re.fullmatch(r"[\w ]*", value):
        raise WLParseError("This formula has text in it that is no plain name.")
    return value


class PyCodeBuilder:
    """Emits clean, standalone pure-SymPy Python code from normalized WL ASTs."""

    def __init__(self, ctx: WLContext, user_names: Optional[Set[str]] = None):
        self.ctx = ctx
        self.user_names: Set[str] = set(user_names or ())
        self.needed_sympy: Set[str] = set()
        self._aliases: Dict[str, str] = {}

    def register_user_name(self, raw_name: str, is_function: bool = False) -> str:
        py_name = _to_safe_py_name(raw_name, self.ctx, is_function=is_function)
        self.user_names.add(py_name)
        return py_name

    def use_sympy(self, name: str) -> str:
        self.needed_sympy.add(name)
        if name in self.user_names:
            alias = f"sp_{name}"
            self._aliases[name] = alias
            return alias
        return name

    def emit_imports(self, extra_lines: Sequence[str] = ()) -> str:
        items = []
        for name in sorted(self.needed_sympy):
            if name in self._aliases:
                items.append(f"{name} as {self._aliases[name]}")
            else:
                items.append(name)
        lines = []
        if items:
            lines.append(f"from sympy import {', '.join(items)}")
        lines.extend(extra_lines)
        return "\n".join(lines)

    def emit_expr(self, node: Any, parent_prec: int = 0, transform_var_map: Optional[Dict[Tuple[str, str], str]] = None) -> str:
        txt, prec = self._emit(node, transform_var_map=transform_var_map)
        if prec < parent_prec:
            return f"({txt})"
        return txt

    def _emit_num(self, raw: str) -> Tuple[str, int]:
        if "*^" in raw:
            mant, exp = raw.split("*^", 1)
            return f"{self.use_sympy('Rational')}('{mant}')*10**({int(exp)})", _OP_PREC["Times"]
        if "." in raw or "e" in raw.lower():
            return f"{self.use_sympy('Rational')}('{raw}')", _OP_PREC["Primary"]
        return raw, _OP_PREC["Primary"]

    def _emit_call_args(self, args: Sequence[Any], transform_var_map: Optional[Dict[Tuple[str, str], str]] = None) -> str:
        return ", ".join(self.emit_expr(a, 0, transform_var_map) for a in args)

    def _extract_opt(self, args: Sequence[Any], opt_name: str) -> Tuple[List[Any], Optional[Any]]:
        pos: List[Any] = []
        found = None
        for a in args:
            if isinstance(a, Call) and isinstance(a.head, Sym) and a.head.name in ("Rule", "RuleDelayed") and len(a.args) == 2:
                if isinstance(a.args[0], Sym) and a.args[0].name == opt_name:
                    found = a.args[1]
                continue
            pos.append(a)
        return pos, found

    def _emit_range(self, node: Any, tvm: Optional[Dict[Tuple[str, str], str]] = None) -> str:
        if isinstance(node, Lst):
            items = node.items
            if len(items) == 1:
                return self.emit_expr(items[0], 0, tvm)
            if len(items) == 2:
                return f"({self.emit_expr(items[0], 0, tvm)}, 1, {self.emit_expr(items[1], 0, tvm)})"
            if len(items) >= 3:
                return f"({self.emit_expr(items[0], 0, tvm)}, {self.emit_expr(items[1], 0, tvm)}, {self.emit_expr(items[2], 0, tvm)})"
        return self.emit_expr(node, 0, tvm)

    def _emit_ft_ast(self, expr_ast: Any, t_ast: Any, w_ast: Any, fp_ast: Optional[Any], tvm: Optional[Dict[Tuple[str, str], str]]) -> Tuple[str, int]:
        b_str = "1"
        if fp_ast is not None and isinstance(fp_ast, Lst) and len(fp_ast.items) == 2:
            b_str = self.emit_expr(fp_ast.items[1], 0, tvm)
        w_str = self.emit_expr(w_ast, _OP_PREC["Times"], tvm)
        tname = t_ast.name if isinstance(t_ast, Sym) else ""

        def rec(n: Any, p_prec: int = 0) -> str:
            if isinstance(n, Call) and isinstance(n.head, Sym):
                h = n.head.name
                if h == "Equal" and len(n.args) == 2:
                    return f"{self.use_sympy('Eq')}({rec(n.args[0])}, {rec(n.args[1])})"
                if h == "Plus":
                    out = " + ".join(rec(a, _OP_PREC["Plus"]) for a in n.args)
                    return f"({out})" if _OP_PREC["Plus"] < p_prec else out
                if h == "Divide" and len(n.args) == 2 and not (tname and _ast_contains_sym(n.args[1], tname)):
                    den = self.emit_expr(n.args[1], _OP_PREC["Divide"] + 1, tvm)
                    out = f"{rec(n.args[0], _OP_PREC['Divide'])}/{den}"
                    return f"({out})" if _OP_PREC["Divide"] < p_prec else out
                if h == "Times":
                    parts = [rec(a, _OP_PREC["Times"]) if (tname and _ast_contains_sym(a, tname)) else self.emit_expr(a, _OP_PREC["Times"], tvm) for a in n.args]
                    out = "*".join(parts)
                    return f"({out})" if _OP_PREC["Times"] < p_prec else out
                if h == "D" and len(n.args) == 2:
                    spec = n.args[1]
                    order = 1
                    var = spec
                    if isinstance(spec, Lst) and len(spec.items) == 2:
                        var = spec.items[0]
                        if isinstance(spec.items[1], Num):
                            order = int(spec.items[1].raw)
                    if var == t_ast:
                        i_sym = self.use_sympy("I")
                        factor = f"(-{i_sym}*{w_str})" if b_str == "1" else f"(-{i_sym}*{b_str}*{w_str})"
                        if order != 1:
                            factor = f"{factor}**{order}"
                        out = f"{factor}*{rec(n.args[0], _OP_PREC['Times'])}"
                        return f"({out})" if _OP_PREC["Times"] < p_prec else out
                if h not in BUILTIN_FUNCS and len(n.args) == 1 and n.args[0] == t_ast:
                    key = ("FT", h)
                    if tvm is not None and key in tvm:
                        return tvm[key]
                    return f"FT_{_to_safe_py_name(h, self.ctx, is_function=True)}"
            return self.emit_expr(n, p_prec, tvm)

        return rec(expr_ast), _OP_PREC["Primary"]

    def _emit(self, node: Any, transform_var_map: Optional[Dict[Tuple[str, str], str]] = None) -> Tuple[str, int]:
        tvm = transform_var_map
        if isinstance(node, Num):
            return self._emit_num(node.raw)
        if isinstance(node, Str):
            return repr(plain_text(node.value)), _OP_PREC["Primary"]
        if isinstance(node, Lst):
            items = ", ".join(self.emit_expr(x, 0, tvm) for x in node.items)
            return f"[{items}]", _OP_PREC["Primary"]
        if isinstance(node, Sym):
            if node.name in _WL_PY_CONSTS:
                cname = _WL_PY_CONSTS[node.name]
                if cname in ("True", "False"):
                    return cname, _OP_PREC["Primary"]
                return self.use_sympy(cname), _OP_PREC["Primary"]
            return _to_safe_py_name(node.name, self.ctx), _OP_PREC["Primary"]

        if not isinstance(node, Call):
            return str(node), _OP_PREC["Primary"]

        # Derivative[n][f][x]
        if isinstance(node.head, Call) and isinstance(node.head.head, Call):
            outer = node.head.head
            if isinstance(outer.head, Sym) and outer.head.name == "Derivative":
                fn_ast = node.head.args[0]
                applied = self.emit_expr(Call(fn_ast, node.args), 0, tvm)
                diff_args = []
                for arg, ord_ast in zip(node.args, outer.args):
                    arg_s = self.emit_expr(arg, 0, tvm)
                    ord_s = self.emit_expr(ord_ast, 0, tvm)
                    if ord_s == "1":
                        diff_args.append(arg_s)
                    elif ord_s != "0":
                        diff_args.append(f"{arg_s}, {ord_s}")
                return f"{self.use_sympy('diff')}({applied}, {', '.join(diff_args)})", _OP_PREC["Primary"]

        if not isinstance(node.head, Sym):
            return f"{self.emit_expr(node.head, _OP_PREC['Primary'], tvm)}({self._emit_call_args(node.args, tvm)})", _OP_PREC["Primary"]

        h = node.head.name
        args = node.args

        if h in ("Hold", "HoldForm", "Evaluate") and len(args) == 1:
            return self._emit(args[0], tvm)

        if h == "Subscript":
            if args and isinstance(args[0], Sym) and args[0].name in self.ctx.running_sub_bases:
                return f"{_to_safe_py_name(args[0].name, self.ctx)}({self._emit_call_args(args[1:], tvm)})", _OP_PREC["Primary"]
            parts = "_".join(_clean_ident_part(a.value if isinstance(a, Str) else _ast_to_simple_display(a)) for a in args)
            return parts or "sub", _OP_PREC["Primary"]

        if h == "Plus":
            if not args:
                return "0", _OP_PREC["Primary"]
            out_parts: List[str] = []
            for idx, a in enumerate(args):
                # Render + (-1 * expr) cleanly as - expr
                if isinstance(a, Call) and isinstance(a.head, Sym) and a.head.name == "Times" and len(a.args) == 2 and isinstance(a.args[0], Num) and a.args[0].raw == "-1":
                    rhs_s = self.emit_expr(a.args[1], _OP_PREC["Plus"] + 1, tvm)
                    if idx == 0:
                        out_parts.append(f"-{rhs_s}")
                    else:
                        out_parts.append(f" - {rhs_s}")
                elif isinstance(a, Num) and a.raw.startswith("-") and idx > 0:
                    out_parts.append(f" - {a.raw[1:]}")
                else:
                    s = self.emit_expr(a, _OP_PREC["Plus"], tvm)
                    if idx == 0:
                        out_parts.append(s)
                    else:
                        out_parts.append(f" + {s}")
            return "".join(out_parts), _OP_PREC["Plus"]

        if h == "Times":
            if not args:
                return "1", _OP_PREC["Primary"]
            if len(args) == 2 and isinstance(args[0], Num) and args[0].raw == "-1":
                rhs_s = self.emit_expr(args[1], _OP_PREC["Unary"], tvm)
                return f"-{rhs_s}", _OP_PREC["Unary"]
            parts = [self.emit_expr(a, _OP_PREC["Times"], tvm) for a in args]
            # Collapse -1 * x in leading position
            if isinstance(args[0], Num) and args[0].raw == "-1" and len(parts) > 1:
                return "-" + "*".join(parts[1:]), _OP_PREC["Unary"]
            return "*".join(parts), _OP_PREC["Times"]

        if h == "Divide" and len(args) == 2 and all(isinstance(a, Num) and re.fullmatch(r"-?\d+", a.raw) for a in args):
            # Python makes a rounded number of 1/3.
            return f"{self.use_sympy('Rational')}({args[0].raw}, {args[1].raw})", _OP_PREC["Primary"]
        if h == "Divide" and len(args) == 2:
            num = self.emit_expr(args[0], _OP_PREC["Divide"], tvm)
            den = self.emit_expr(args[1], _OP_PREC["Divide"] + 1, tvm)
            return f"{num}/{den}", _OP_PREC["Divide"]

        if h == "Power" and len(args) == 2:
            base = self.emit_expr(args[0], _OP_PREC["Power"] + 1, tvm)
            # Negative/fraction exponent gets parens for clarity if compound
            exp = self.emit_expr(args[1], _OP_PREC["Power"], tvm)
            if isinstance(args[1], Call) and isinstance(args[1].head, Sym) and args[1].head.name in ("Times", "Divide"):
                exp = f"({exp})"
            return f"{base}**{exp}", _OP_PREC["Power"]

        if h == "Log":
            if len(args) == 1:
                return f"{self.use_sympy('log')}({self.emit_expr(args[0], 0, tvm)})", _OP_PREC["Primary"]
            if len(args) == 2:
                return f"{self.use_sympy('log')}({self.emit_expr(args[1], 0, tvm)}, {self.emit_expr(args[0], 0, tvm)})", _OP_PREC["Primary"]
        if h == "Log10" and len(args) == 1:
            return f"{self.use_sympy('log')}({self.emit_expr(args[0], 0, tvm)}, 10)", _OP_PREC["Primary"]
        if h == "Log2" and len(args) == 1:
            return f"{self.use_sympy('log')}({self.emit_expr(args[0], 0, tvm)}, 2)", _OP_PREC["Primary"]
        if h == "ArcTan":
            if len(args) == 1:
                return f"{self.use_sympy('atan')}({self.emit_expr(args[0], 0, tvm)})", _OP_PREC["Primary"]
            if len(args) == 2:
                return f"{self.use_sympy('atan2')}({self.emit_expr(args[1], 0, tvm)}, {self.emit_expr(args[0], 0, tvm)})", _OP_PREC["Primary"]
        if h == "Rational" and len(args) == 2:
            return f"{self.use_sympy('Rational')}({self.emit_expr(args[0], 0, tvm)}, {self.emit_expr(args[1], 0, tvm)})", _OP_PREC["Primary"]
        if h == "Complex" and len(args) == 2:
            return f"{self.emit_expr(args[0], _OP_PREC['Plus'], tvm)} + {self.use_sympy('I')}*{self.emit_expr(args[1], _OP_PREC['Times'], tvm)}", _OP_PREC["Plus"]
        if h == "UnitStep" and len(args) == 1:
            return f"{self.use_sympy('Heaviside')}({self.emit_expr(args[0], 0, tvm)}, 1)", _OP_PREC["Primary"]
        if h == "HeavisideTheta" and len(args) == 1:
            return f"{self.use_sympy('Heaviside')}({self.emit_expr(args[0], 0, tvm)}, {self.use_sympy('Rational')}(1, 2))", _OP_PREC["Primary"]
        if h == "Gamma":
            fn = "gamma" if len(args) == 1 else "uppergamma"
            return f"{self.use_sympy(fn)}({self._emit_call_args(args, tvm)})", _OP_PREC["Primary"]
        if h == "N" and len(args) >= 1:
            return f"{self.use_sympy('N')}({self.emit_expr(args[0], 0, tvm)})", _OP_PREC["Primary"]

        if h in _WL_PY_FUNCS:
            fn = self.use_sympy(_WL_PY_FUNCS[h])
            return f"{fn}({self._emit_call_args(args, tvm)})", _OP_PREC["Primary"]

        # Calculus
        if h == "D" and len(args) >= 2:
            expr_s = self.emit_expr(args[0], 0, tvm)
            specs = []
            for spec in args[1:]:
                if isinstance(spec, Lst) and len(spec.items) == 2:
                    specs.append(f"{self.emit_expr(spec.items[0], 0, tvm)}, {self.emit_expr(spec.items[1], 0, tvm)}")
                else:
                    specs.append(self.emit_expr(spec, 0, tvm))
            return f"{self.use_sympy('diff')}({expr_s}, {', '.join(specs)})", _OP_PREC["Primary"]
        if h in ("Integrate", "NIntegrate") and len(args) >= 2:
            pos, _ = self._extract_opt(args, "Assumptions")
            body = self.emit_expr(pos[0], 0, tvm)
            ranges = ", ".join(self._emit_range(r, tvm) for r in reversed(pos[1:]))
            return f"{self.use_sympy('integrate')}({body}, {ranges})", _OP_PREC["Primary"]
        if h in ("Sum", "NSum") and len(args) >= 2:
            pos, _ = self._extract_opt(args, "WorkingPrecision")
            body = self.emit_expr(pos[0], 0, tvm)
            ranges = ", ".join(self._emit_range(r, tvm) for r in reversed(pos[1:]))
            return f"{self.use_sympy('summation')}({body}, {ranges})", _OP_PREC["Primary"]
        if h in ("Product", "NProduct") and len(args) >= 2:
            pos, _ = self._extract_opt(args, "WorkingPrecision")
            body = self.emit_expr(pos[0], 0, tvm)
            ranges = ", ".join(self._emit_range(r, tvm) for r in reversed(pos[1:]))
            return f"{self.use_sympy('product')}({body}, {ranges})", _OP_PREC["Primary"]
        if h == "Limit" and len(args) >= 2:
            var_ast, pt_ast = _limit_target(args[1])
            _, dir_opt = self._extract_opt(args[2:], "Direction")
            expr_s = self.emit_expr(args[0], 0, tvm)
            var_s, pt_s = self.emit_expr(var_ast, 0, tvm), self.emit_expr(pt_ast, 0, tvm)
            return f"{self.use_sympy('limit')}({expr_s}, {var_s}, {pt_s}, dir='{_limit_direction(dir_opt)}')", _OP_PREC["Primary"]
        if h == "Series" and len(args) == 2 and isinstance(args[1], Lst) and len(args[1].items) == 3:
            expr_s = self.emit_expr(args[0], 0, tvm)
            x_s = self.emit_expr(args[1].items[0], 0, tvm)
            x0_s = self.emit_expr(args[1].items[1], 0, tvm)
            ord_s = self.emit_expr(args[1].items[2], 0, tvm)
            return f"{self.use_sympy('series')}({expr_s}, {x_s}, {x0_s}, {ord_s} + 1)", _OP_PREC["Primary"]
        if h == "Normal" and len(args) == 1:
            return f"{self.emit_expr(args[0], _OP_PREC['Primary'], tvm)}.removeO()", _OP_PREC["Primary"]
        if h == "Residue" and len(args) == 2 and isinstance(args[1], Lst) and len(args[1].items) == 2:
            return f"{self.use_sympy('residue')}({self.emit_expr(args[0], 0, tvm)}, {self.emit_expr(args[1].items[0], 0, tvm)}, {self.emit_expr(args[1].items[1], 0, tvm)})", _OP_PREC["Primary"]
        if h == "FourierTransform" and len(args) >= 3:
            pos, fp = self._extract_opt(args, "FourierParameters")
            return self._emit_ft_ast(pos[0], pos[1], pos[2], fp, tvm)
        if h == "LaplaceTransform" and len(args) >= 3:
            pos, _ = self._extract_opt(args, "Assumptions")
            return f"{self.use_sympy('laplace_transform')}({self.emit_expr(pos[0], 0, tvm)}, {self.emit_expr(pos[1], 0, tvm)}, {self.emit_expr(pos[2], 0, tvm)}, noconds=True)", _OP_PREC["Primary"]

        # Relations & logic
        if h == "Equal" and len(args) == 2:
            return f"{self.use_sympy('Eq')}({self.emit_expr(args[0], 0, tvm)}, {self.emit_expr(args[1], 0, tvm)})", _OP_PREC["Primary"]
        if h == "Unequal" and len(args) == 2:
            return f"{self.use_sympy('Ne')}({self.emit_expr(args[0], 0, tvm)}, {self.emit_expr(args[1], 0, tvm)})", _OP_PREC["Primary"]
        rel_ops = {"Less": "<", "LessEqual": "<=", "Greater": ">", "GreaterEqual": ">="}
        if h in rel_ops and len(args) == 2:
            return f"{self.emit_expr(args[0], _OP_PREC['Rel'] + 1, tvm)} {rel_ops[h]} {self.emit_expr(args[1], _OP_PREC['Rel'] + 1, tvm)}", _OP_PREC["Rel"]
        if h == "And":
            return f"{self.use_sympy('And')}({self._emit_call_args(args, tvm)})", _OP_PREC["Primary"]
        if h == "Or":
            return f"{self.use_sympy('Or')}({self._emit_call_args(args, tvm)})", _OP_PREC["Primary"]
        if h == "Not" and len(args) == 1:
            return f"{self.use_sympy('Not')}({self.emit_expr(args[0], 0, tvm)})", _OP_PREC["Primary"]
        if h == "Implies" and len(args) == 2:
            return f"{self.use_sympy('Implies')}({self.emit_expr(args[0], 0, tvm)}, {self.emit_expr(args[1], 0, tvm)})", _OP_PREC["Primary"]

        if h == "List":
            return f"[{self._emit_call_args(args, tvm)}]", _OP_PREC["Primary"]
        if h == "Dot":
            parts = [self.emit_expr(a, _OP_PREC["Times"], tvm) for a in args]
            return " @ ".join(parts), _OP_PREC["Times"]
        if h == "NonCommutativeMultiply":
            parts = [self.emit_expr(a, _OP_PREC["Times"], tvm) for a in args]
            return " * ".join(parts), _OP_PREC["Times"]
        if h == "Commutator" and len(args) == 2:
            a = self.emit_expr(args[0], _OP_PREC["Times"], tvm)
            b = self.emit_expr(args[1], _OP_PREC["Times"], tvm)
            return f"({a}*{b} - {b}*{a})", _OP_PREC["Primary"]
        if h == "Anticommutator" and len(args) == 2:
            a = self.emit_expr(args[0], _OP_PREC["Times"], tvm)
            b = self.emit_expr(args[1], _OP_PREC["Times"], tvm)
            return f"({a}*{b} + {b}*{a})", _OP_PREC["Primary"]
        if h == "Transpose" and len(args) == 1:
            return f"{self.emit_expr(args[0], _OP_PREC['Primary'], tvm)}.T", _OP_PREC["Primary"]
        if h == "ConjugateTranspose" and len(args) == 1:
            return f"{self.emit_expr(args[0], _OP_PREC['Primary'], tvm)}.H", _OP_PREC["Primary"]
        if h == "Inverse" and len(args) == 1:
            return f"{self.emit_expr(args[0], _OP_PREC['Primary'], tvm)}.inv()", _OP_PREC["Primary"]
        if h == "Tr" and len(args) == 1:
            return f"{self.emit_expr(args[0], _OP_PREC['Primary'], tvm)}.trace()", _OP_PREC["Primary"]
        if h == "Det" and len(args) == 1:
            return f"{self.emit_expr(args[0], _OP_PREC['Primary'], tvm)}.det()", _OP_PREC["Primary"]
        if h == "MatrixExp" and len(args) == 1:
            return f"{self.emit_expr(args[0], _OP_PREC['Primary'], tvm)}.exp()", _OP_PREC["Primary"]
        if h == "MatrixPower" and len(args) == 2:
            return f"({self.emit_expr(args[0], _OP_PREC['Power'] + 1, tvm)}**{self.emit_expr(args[1], _OP_PREC['Power'], tvm)})", _OP_PREC["Power"]
        if h == "IdentityMatrix" and len(args) == 1:
            return f"{self.use_sympy('eye')}({self.emit_expr(args[0], 0, tvm)})", _OP_PREC["Primary"]
        if h in ("KroneckerProduct", "PseudoInverse", "MatrixLog", "Matrices", "Vectors") or h.endswith("MatrixQ"):
            return f"{h}({self._emit_call_args(args, tvm)})", _OP_PREC["Primary"]

        # Uninterpreted user/paper function call (e.g. chi(omega), f(x))
        fn_name = _to_safe_py_name(h, self.ctx, is_function=True)
        return f"{fn_name}({self._emit_call_args(args, tvm)})", _OP_PREC["Primary"]


def topo_sort_rules(rules: Sequence[Rule]) -> List[Rule]:
    """Order definitions so dependencies appear before dependents, keeping listed order when independent."""
    name_to_idx: Dict[str, int] = {}
    for i, r in enumerate(rules):
        if isinstance(r.lhs, Sym):
            name_to_idx[r.lhs.name] = i
    visited: Set[int] = set()
    ordered: List[Rule] = []

    def dfs(i: int, stack: Set[int]) -> None:
        if i in visited or i in stack:
            return
        stack.add(i)
        r = rules[i]
        param_set = set(r.params)

        def deps(n: Any) -> None:
            if isinstance(n, Sym):
                if n.name not in param_set and n.name in name_to_idx:
                    j = name_to_idx[n.name]
                    if j != i:
                        dfs(j, stack)
            elif isinstance(n, Call):
                deps(n.head)
                for a in n.args:
                    deps(a)
            elif isinstance(n, Lst):
                for x in n.items:
                    deps(x)

        deps(r.rhs)
        stack.discard(i)
        visited.add(i)
        ordered.append(r)

    for i in range(len(rules)):
        dfs(i, set())
    return ordered


def emit_symbol_declarations(
    raw_names: Sequence[str],
    assump_map: Dict[str, Dict[str, Any]],
    ctx: WLContext,
    builder: PyCodeBuilder,
) -> List[str]:
    """Group symbols with identical assumption kwargs into compact `symbols(...)` declaration lines."""
    # Stable order of appearance with deduplication
    seen: Set[str] = set()
    groups: Dict[Tuple[Tuple[str, bool], ...], List[str]] = {}
    for raw in raw_names:
        if raw in seen:
            continue
        seen.add(raw)
        py_name = builder.register_user_name(raw)
        props = assump_map.get(raw, {})
        key = tuple(sorted((k, bool(v)) for k, v in props.items() if v is True))
        groups.setdefault(key, []).append(py_name)

    lines: List[str] = []
    for key, names in groups.items():
        lhs = ", ".join(names)
        names_str = " ".join(names)
        sym_fn = builder.use_sympy("symbols")
        if key:
            kwargs = ", ".join(f"{k}=True" for k, _ in key)
            lines.append(f"{lhs} = {sym_fn}('{names_str}', {kwargs})")
        else:
            lines.append(f"{lhs} = {sym_fn}('{names_str}')")
    return lines


def emit_rule_definitions(
    rules: Sequence[Rule],
    ctx: WLContext,
    builder: PyCodeBuilder,
    tvm: Optional[Dict[Tuple[str, str], str]] = None,
) -> List[str]:
    """Emit unexpanded Python definitions (constants and lambdas) in topological order."""
    ordered = topo_sort_rules(rules)
    lines: List[str] = []
    for r in ordered:
        if not isinstance(r.lhs, Sym):
            continue
        py_lhs = builder.register_user_name(r.lhs.name, is_function=bool(r.params))
        if r.params:
            py_params = [_to_safe_py_name(p, ctx) for p in r.params]
            body = builder.emit_expr(r.rhs, 0, tvm)
            lines.append(f"{py_lhs} = lambda {', '.join(py_params)}: {body}")
        else:
            body = builder.emit_expr(r.rhs, 0, tvm)
            lines.append(f"{py_lhs} = {body}")
    return lines
