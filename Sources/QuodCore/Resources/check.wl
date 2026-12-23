(* Quod's checker. Paste it with the call below it into Mathematica to repeat a check: this is the script Quod ran.
   quodCheck[definitions, assumptions, steps]     A step's claim that is an equation is checked as its two sides.
     definitions  Hold[symbol :> value, ...], replaced in everything before anything is evaluated
     assumptions  Hold[predicate, ...]
     steps        {{Hold[left, right], tolerance or None} or {Hold[claim], None}, ...}
                  {Hold[name, formula], None, Hold[equation, ...]} asks whether the assumptions and these equations imply
                  name == formula for all values. Unless the answer is True, the equations are solved for the name to show what
                  comes out instead.
   Random draws are seeded, so a repeat gives the same answer. *)
quodCheck[defsIn_Hold, givenIn_Hold, stepsIn_List] := Module[
  {defs, given, steps, subs, loose, running, atoms, named, isIndexed, indexedHeads, exact, isName, rules, eqRules, substitute, circular, assumParts, scalarAssumParts, matAssumParts, assum, scalarAssum, varsOf, symHead, dummy, domainNames, hidden = {}, stopAt, within, unknownQ, holdTogether, assumState, trusted, oneOf,
   matPredMap, matPredRules, matPredBack, quodMatProp, ncProd, matHeads, opHeads, ncHeads, matrixHeadsAll,
   isMatOrOpAssumQ, checkMatAssumClash, extractMatSpecs, checkNonCommutative, checkMatrix,
   inert, areaOf, sumOf, productOf, apart, atPoint, sizeOf, tex, text, checkOne, shownDef, results, solveFor, decide, asWritten, shownText, bind, worded,
   dimsNamed, madeSizes = {}, avgOf, avgHeads, avgParts, moreAssum = {}},
  symHead = Head[Unevaluated[dummy]];
  (* Intercept *MatrixQ predicates while still inside Hold so WL doesn't evaluate HermitianMatrixQ[A] to False. *)
  matPredMap = {
    HermitianMatrixQ -> "hermitian",
    AntihermitianMatrixQ -> "antihermitian",
    SymmetricMatrixQ -> "symmetric",
    AntisymmetricMatrixQ -> "antisymmetric",
    UnitaryMatrixQ -> "unitary",
    OrthogonalMatrixQ -> "orthogonal",
    PositiveDefiniteMatrixQ -> "pd",
    PositiveSemidefiniteMatrixQ -> "psd",
    DiagonalMatrixQ -> "diagonal",
    NormalMatrixQ -> "normal",
    InvertibleMatrixQ -> "invertible"};
  matPredRules = Map[With[{head = First[#], tag = Last[#]}, HoldPattern[head[arg_]] :> quodMatProp[tag, arg]] &, matPredMap];
  matPredBack = Map[With[{head = First[#], tag = Last[#]}, quodMatProp[tag, arg_] :> head[arg]] &, matPredMap];
  matHeads = {Dot, Transpose, ConjugateTranspose, Inverse, PseudoInverse, Tr, Det, MatrixExp, MatrixLog, MatrixPower, KroneckerProduct, Eigenvalues, IdentityMatrix, DiagonalMatrix};
  ncHeads = {NonCommutativeMultiply, Commutator, Anticommutator};
  matrixHeadsAll = Join[matHeads, {Matrices, Vectors, quodMatProp}, ncHeads];
  (* A subscripted name such as Subscript[w, 0] is a name of its own: putting in a value for w, or differentiating by w, must not
     touch it. So each gets a fresh symbol here, and its own name back when shown. One with a running index, as in a sum, keeps it. *)
  subs = DeleteDuplicates@Cases[{defsIn, givenIn, stepsIn}, _Subscript, {0, Infinity}, Heads -> True];
  loose = DeleteDuplicates@Cases[{defsIn, givenIn, stepsIn} /. _Subscript :> 1, s_ /; Head[Unevaluated[s]] === symHead :> Hold[s], {0, Infinity}];
  running = DeleteDuplicates[First /@ Select[subs, ! FreeQ[List @@ Rest[#], s_ /; Head[Unevaluated[s]] === symHead && MemberQ[loose, Hold[s]]] &]];
  atoms = Join[
    Map[With[{sub = #, fresh = Module[{s}, s]}, sub -> fresh] &, Select[subs, ! MemberQ[running, First[#]] &]],
    Map[With[{base = #, fresh = Module[{s}, s]}, Subscript[base, label__] :> fresh[label]] &, running]];
  {defs, given, steps} = {defsIn, givenIn, stepsIn} /. atoms;
  given = given /. matPredRules;
  steps = steps /. matPredRules;
  (* An average over randomness is written Expectation[x], with one argument. It stays inert under a head of the checker's own, which
     knows only that averages are linear, that independent quantities average separately, and what the assumptions say of them. *)
  {defs, given, steps} = {defs, given, steps} //. HoldPattern[Expectation[e_]] :> avgOf[e];
  avgHeads = avgOf | Independent | RandomQuantity;
  (* A size that nothing states is a symbol of the checker's own: it is written as a letter the selection doesn't use. *)
  dimsNamed[e_] := Module[{sizes, free},
    sizes = Select[madeSizes, ! FreeQ[{e}, #] &];
    If[sizes === {}, Return[e, Module]];
    free = Select[{n, m, k, p, q, r}, FreeQ[{defsIn, givenIn, stepsIn}, #] &];
    e /. Thread[Take[sizes, UpTo[Length[free]]] -> Take[free, UpTo[Length[sizes]]]]];
  named[e_] := dimsNamed[e /. matPredBack /. avgOf -> "Expectation"] //. (atoms /. {(a_ -> b_) :> (b -> a), (Verbatim[RuleDelayed][Subscript[base_, __], fresh_[__]]) :> (fresh[l__] :> Subscript[base, l])});
  tex[h_] := Quiet@Check[StringTake[ToString[TeXForm[named[h] /. KroneckerProduct -> CircleTimes]], UpTo[6000]], ""];
  text[e_] := StringTake[StringReplace[ToString[named[e] /. {areaOf -> "Integrate", sumOf -> "Sum", productOf -> "Product"}, InputForm],
      {"\"Integrate\"[" -> "Integrate[", "\"Sum\"[" -> "Sum[", "\"Product\"[" -> "Product[", "\"Expectation\"[" -> "Expectation["}], UpTo[3000]];
  isIndexed[e_] := MemberQ[indexedHeads, Head[e]];
  indexedHeads = Cases[atoms, Verbatim[RuleDelayed][_, fresh_[__]] :> fresh];
  (* Decimals become the exact numbers they are written as, so rounding can't hide or fake a difference. *)
  (* What is asked for numerically is read as its exact form too: worked out at once, it would be rounded to 16 digits. *)
  exact[h_] := (h //. {
      HoldPattern[NIntegrate[body_, ranges__List, ___Rule]] :> Integrate[body, ranges],
      HoldPattern[NSum[body_, ranges__List, ___Rule]] :> Sum[body, ranges],
      HoldPattern[NProduct[body_, ranges__List, ___Rule]] :> Product[body, ranges]}) /. r_Real :> With[{q = Rationalize[r, 0]}, q /; True];
  isName[s_] := (Head[s] === symHead || isIndexed[s]) && ! NumericQ[s];
  rules = List @@ exact[defs];
  (* An assumption "name == value" fixes the name, so it is replaced as a definition is. *)
  eqRules = Cases[exact[given], HoldPattern[Equal[s_, e_]] /; isName[s] && FreeQ[Hold[e], s] && FreeQ[rules[[All, 1]], s] :> (s :> e), {1}];
  eqRules = DeleteDuplicatesBy[eqRules, First];
  rules = Join[rules, eqRules];
  substitute[h_] := Nest[# /. rules &, h, Length[rules]];
  circular = rules =!= {} && AnyTrue[rules[[All, 1]], ! FreeQ[substitute[Hold @@ {#}], #] &];
  domainNames = {True, False, None, Null, Infinity, Indeterminate, Reals, Integers, Rationals, Complexes, Algebraics, Primes, Booleans,
    PositiveReals, NegativeReals, NonNegativeReals, NonPositiveReals, PositiveIntegers, NegativeIntegers, NonNegativeIntegers,
    NonPositiveIntegers, PositiveRationals, NegativeRationals, NonNegativeRationals, NonPositiveRationals,
    Matrices, Vectors, Symmetric, Antisymmetric, Hermitian, Commutator, Anticommutator, InvertibleMatrixQ};
  varsOf[expr_] := Join[
    DeleteDuplicates@Cases[{expr}, e_ /; isIndexed[e], {0, Infinity}],
    DeleteDuplicates@Cases[{expr} /. e_ /; isIndexed[e] :> 1,
      s_ /; Head[Unevaluated[s]] === symHead && ! NumericQ[s] && ! MemberQ[domainNames, s] && ! MemberQ[hidden, s], {0, Infinity}]];
  assumParts = If[circular, {}, DeleteCases[List @@ substitute[exact[given]], True]];
  assumParts = Flatten[If[Head[#] === And, List @@ #, {#}] & /@ assumParts];
  (* What is said of averages and of what is random goes only to the steps that have an average in them. *)
  avgParts = Select[assumParts, ! FreeQ[#, avgHeads] &];
  assumParts = Select[assumParts, FreeQ[#, avgHeads] &];
  (* A quantity and its mean have the same shape, so a stated mean gives the size of one from the other. Nothing else carries over:
     the mean of complex matrices can be real. *)
  Module[{shapes, note, shapeOf, x, y, found},
    shapes = <||>;
    note[lhs_, shape_] := Scan[If[isName[#] && ! KeyExistsQ[shapes, #], shapes[#] = shape] &, If[MemberQ[{Alternatives, List}, Head[lhs]], List @@ lhs, {lhs}]];
    Cases[assumParts, HoldPattern[Element[lhs_, (h : Matrices | Vectors)[size_, ___]]] :> note[lhs, h[size, Complexes]], {0, Infinity}];
    shapeOf[e_] := Which[isName[e], Lookup[shapes, e, None],
      MatchQ[e, IdentityMatrix[_]], Matrices[{First[e], First[e]}, Complexes],
      MemberQ[{Plus, Times}, Head[e]], SelectFirst[shapeOf /@ List @@ e, # =!= None &, None],
      True, None];
    Do[Cases[avgParts, (HoldPattern[Equal[avgOf[a_], b_]] | HoldPattern[Equal[b_, avgOf[a_]]]) :> (
        {x, y} = {a, b /. avgOf[z_] :> z};
        Do[If[isName[one[[1]]] && ! KeyExistsQ[shapes, one[[1]]] && (found = shapeOf[one[[2]]]) =!= None,
            shapes[one[[1]]] = found; AppendTo[assumParts, Element[one[[1]], found]]],
          {one, {{x, y}, {y, x}}}]), {0, Infinity}], {3}]];
  (* Partition assumptions into scalar vs matrix/operator so FindInstance doesn't choke on Matrices[...] or *MatrixQ. *)
  isMatOrOpAssumQ[p_] := ! FreeQ[p, Alternatives @@ matrixHeadsAll] ||
    MatchQ[p, HoldPattern[Element[_, _Matrices | _Vectors]]];
  scalarAssumParts = Select[assumParts, ! isMatOrOpAssumQ[#] &];
  matAssumParts = Select[assumParts, isMatOrOpAssumQ];
  (* Known matrix/vector/operator symbols from assumptions must also be excluded from scalar consistency checks if referenced bare. *)
  Module[{matSyms},
    matSyms = DeleteDuplicates@Join[
      Cases[matAssumParts, HoldPattern[Element[lhs_, _Matrices | _Vectors]] :> Cases[If[Head[lhs] === Alternatives || Head[lhs] === List, List @@ lhs, {lhs}], s_ /; isName[s]], {0, Infinity}] // Flatten,
      Cases[matAssumParts, quodMatProp[_, s_ /; isName[s]] :> s, {0, Infinity}]];
    If[matSyms =!= {},
      matAssumParts = Join[matAssumParts, Select[scalarAssumParts, ! FreeQ[#, Alternatives @@ matSyms] &]];
      scalarAssumParts = Select[scalarAssumParts, FreeQ[#, Alternatives @@ matSyms] &]]];
  assum = If[assumParts === {}, True, And @@ assumParts];
  scalarAssum = If[scalarAssumParts === {}, True, And @@ scalarAssumParts];
  (* Quod stops a script at 90 seconds, so everything here ends before that. *)
  stopAt = AbsoluteTime[] + 75;
  within = Function[{work, seconds, otherwise}, TimeConstrained[work, Max[0.05, Min[seconds, stopAt - AbsoluteTime[]]], otherwise], HoldAll];
  (* Check obvious structural contradictions in matrix assumptions. *)
  checkMatAssumClash[parts_] := Module[{props = <||>, addProp, detZero = {}, clash = False, p, s},
    addProp[sym_, p_] := (props[sym] = DeleteDuplicates@Append[Lookup[props, sym, {}], p]);
    Do[
      Replace[p, {
        quodMatProp[prop_, s_ /; isName[s]] :> addProp[s, prop],
        HoldPattern[Element[lhs_, spec_Matrices]] :>
          With[{syms = Cases[If[Head[lhs] === Alternatives || Head[lhs] === List, List @@ lhs, {lhs}], s_ /; isName[s]]},
            If[Length[spec] >= 2,
              Switch[spec[[2]], Reals, addProp[#, "real"] & /@ syms, _, Null]];
            If[Length[spec] >= 3,
              Switch[spec[[3]],
                _Symmetric, addProp[#, "symmetric"] & /@ syms,
                _Antisymmetric, addProp[#, "antisymmetric"] & /@ syms,
                _Hermitian, addProp[#, "hermitian"] & /@ syms,
                _, Null]]],
        HoldPattern[Equal[Det[s_ /; isName[s]], 0]] :> AppendTo[detZero, s],
        HoldPattern[Unequal[Det[s_ /; isName[s]], 0]] :> addProp[s, "invertible"],
        HoldPattern[Equal[ConjugateTranspose[s_ /; isName[s]], s_]] :> addProp[s, "hermitian"],
        HoldPattern[Equal[ConjugateTranspose[s_ /; isName[s]], -s_]] :> addProp[s, "antihermitian"],
        HoldPattern[Equal[Transpose[s_ /; isName[s]], s_]] :> addProp[s, "symmetric"],
        HoldPattern[Equal[Transpose[s_ /; isName[s]], -s_]] :> addProp[s, "antisymmetric"],
        _ :> Null}],
      {p, parts}];
    Do[
      With[{ps = props[s]},
        If[(MemberQ[ps, "pd"] && (MemberQ[ps, "antihermitian"] || MemberQ[ps, "antisymmetric"])) ||
           (MemberQ[ps, "hermitian"] && MemberQ[ps, "antihermitian"] && (MemberQ[ps, "invertible"] || MemberQ[ps, "pd"] || MemberQ[ps, "unitary"] || MemberQ[ps, "orthogonal"])) ||
           (MemberQ[ps, "symmetric"] && MemberQ[ps, "antisymmetric"] && (MemberQ[ps, "invertible"] || MemberQ[ps, "pd"] || MemberQ[ps, "unitary"] || MemberQ[ps, "orthogonal"])) ||
           (MemberQ[detZero, s] && (MemberQ[ps, "invertible"] || MemberQ[ps, "pd"] || MemberQ[ps, "unitary"] || MemberQ[ps, "orthogonal"])),
          clash = True]],
      {s, Keys[props]}];
    clash];
  (* Can the assumptions hold together at all? If not, everything would follow from them. Each value of an unknown function, such as
     f[x], stands as a symbol of its own, with f[x] == f[y] wherever x == y, so "clash" is certain. "unknown" when Wolfram can't tell. *)
  unknownQ[e_] := ! AtomQ[e] && ! isIndexed[e] && With[{h = Head[e]}, If[Head[h] === symHead, ! NameQ["System`" <> ToString[h]], Head[h] =!= Function]];
  holdTogether[parts_] := Module[{values, names, plain, links, all, vs, found},
    If[parts === {}, Return["fine", Module]];
    values = DeleteDuplicates@Cases[parts, _?unknownQ, {0, Infinity}];
    names = Table[Module[{value}, value], {Length[values]}];
    plain[e_] := e /. Thread[values -> names];
    links = If[Head[values[[#1]]] === Head[values[[#2]]] && Length[values[[#1]]] === Length[values[[#2]]],
        Or @@ Append[MapThread[Unequal, {plain[List @@ values[[#1]]], plain[List @@ values[[#2]]]}], names[[#1]] == names[[#2]]],
        True] & @@@ Subsets[Range[Length[values]], {2}];
    all = And @@ Join[plain[parts], links];
    Which[all === True, "fine", all === False, "clash", True,
      vs = varsOf[all];
      found = If[vs === {}, None, Quiet[FindInstance[all, vs]]];
      Which[found === {}, "clash", MatchQ[found, {{__Rule}}], "fine", True, "unknown"]]];
  assumState = Which[
    circular || assumParts === {}, "fine",
    checkMatAssumClash[matAssumParts], "clash",
    scalarAssumParts === {}, "fine",
    True, within[holdTogether[scalarAssumParts], 2, "unknown"]];
  If[assumState === "unknown" && TrueQ[within[AnyTrue[Subsets[scalarAssumParts, {1, 3}], holdTogether[#] === "clash" &], 3, False]], assumState = "clash"];
  (* Where that stays unknown, a proof may rest only on the assumptions that Wolfram can confirm together. *)
  trusted = {};
  If[assumState === "unknown", within[
    Do[If[within[holdTogether[Append[trusted, oneOf]], 1, "unknown"] === "fine", AppendTo[trusted, oneOf]], {oneOf, scalarAssumParts}], 3, Null]];

  (* Integrals, sums and products that Wolfram leaves as they are. They stay inert until every free symbol has its value, with a name
     of its own for each variable they run over, so that no value is put in for it. *)
  inert = {Integrate -> areaOf, Sum -> sumOf, Product -> productOf};
  apart[e_?AtomQ] := e;
  apart[h_[inner_, ranges__List, ___Rule]] := Module[{body = inner, lists = {ranges}, var, new, at},
    While[MatchQ[body, h[_, __List, ___Rule]], lists = Join[lists, Cases[List @@ Rest[body], _List]]; body = First[body]];
    Do[
      var = First[lists[[at]]]; new = Module[{bound}, bound]; AppendTo[hidden, new];
      body = body /. var -> new;
      lists = Join[Take[lists, at - 1], {ReplacePart[lists[[at]], 1 -> new]}, Drop[lists, at] /. var -> new],
      {at, Length[lists]}];
    h[apart[body], Sequence @@ (apart /@ lists)]] /; MemberQ[{areaOf, sumOf, productOf}, h];
  apart[e_] := apart /@ e;
  (* Their values, to 40 digits (20 over several variables). One that Wolfram warns about gives no number. *)
  atPoint[e_, rules_] := N[e /. rules /. {
      areaOf -> (Check[Quiet[NIntegrate[##, WorkingPrecision -> If[Length[{##}] == 2, 40, 20]], {NIntegrate::slwcon, NIntegrate::inumr}], Indeterminate] &),
      sumOf -> (If[FreeQ[{##}, DirectedInfinity], Sum[##], Check[NSum[##, WorkingPrecision -> 40], Indeterminate]] &),
      productOf -> (If[FreeQ[{##}, DirectedInfinity], Product[##], Check[NProduct[##, WorkingPrecision -> 40], Indeterminate]] &)}, 30];
  (* What a side is made of before its terms cancel, which is what numerical integrals and sums are off by a little of. *)
  sizeOf[e_List, rules_] := Max[sizeOf[#, rules] & /@ e];
  sizeOf[e_Plus, rules_] := Total[sizeOf[#, rules] & /@ List @@ e];
  sizeOf[e_Times, rules_] := Times @@ (sizeOf[#, rules] & /@ List @@ e);
  sizeOf[e_, rules_] := Abs[atPoint[e, rules]];

  (* What the equations give for a name. Whatever else they leave unknown is solved along with it: as many further unknowns as
     there are further equations, taken from what the formula doesn't mention. Of the ways to do that, the one whose answer is
     closest to being written in the formula's own symbols is taken. None when the name can't be had. *)
  solveFor[name_, equations_, formula_, running_] := Module[{transforms, stand, system, others, free, count, choices, best = None, score, got, value},
    transforms = DeleteDuplicates@Cases[equations, _FourierTransform | _LaplaceTransform, {0, Infinity}];
    stand = Table[Module[{image}, image], {Length[transforms]}];
    system = equations /. Thread[transforms -> stand];
    If[FreeQ[system, name], Return[None, Module]];
    free = varsOf[formula];
    others = Complement[varsOf[system], free, {name}, running, stand];
    count = Max[0, Min[Length[system] - 1 - Length[stand], Length[others]]];
    choices = Join[#, stand] & /@ Join @@ Table[Subsets[others, {n}], {n, count, 0, -1}];
    Do[
      If[AbsoluteTime[] > stopAt || (best =!= None && First[First[best]] === 0), Break[]];
      got = Quiet@within[Solve[system, Join[{name}, choice]], 6, $Aborted];
      If[MatchQ[got, {{__Rule}}],
        value = name /. First[got];
        If[value =!= name && Head[value] =!= ConditionalExpression && FreeQ[value, Alternatives @@ Append[choice, name]],
          score = {Length[Complement[varsOf[value], free]], Count[choice, s_ /; ! FreeQ[assumParts, s]]};
          If[best === None || Order[score, First[best]] === 1, best = {score, value, choice}]]],
      {choice, Take[choices, UpTo[40]]}];
    If[best === None, None, Rest[best]]];
  (* The true-or-false statement with the definitions already put in, for where it can't be asked as written. A function's value, a
     subscripted name and a transform each stand as a symbol of their own while Wolfram decides it. *)
  decide[premises_, goal_] := Module[{values, stands, plain, vs},
    values = DeleteDuplicates@Cases[{premises, goal},
      e_ /; MatchQ[e, _FourierTransform | _LaplaceTransform] || isIndexed[e] || unknownQ[e], {0, Infinity}];
    stands = Table[Module[{value}, value], {Length[values]}];
    plain = {And @@ premises, goal} /. Thread[values -> stands];
    vs = varsOf[plain];
    <|"ask" -> With[{v = vs, p = First[plain], g = Last[plain]}, Hold[Resolve[ForAll[v, p, g]]]],
      "vars" -> vs, "premise" -> First[plain], "goal" -> Last[plain],
      "plain" -> Thread[values -> stands], "back" -> Thread[stands -> values]|>];
  (* The statement as written: the listed definitions bound by With, everything else listed as the condition, and the claim. Nothing
     is substituted or rearranged beforehand, so each listed line stands in it. It asks either whether the conditions imply the claim
     for all values (Resolve), or whether the claim simplifies to True under them (FullSimplify). Gives the statement as text and held,
     or None where it can't be put that way: a decimal or a numerical call, and for Resolve also an unknown function or a transform. *)
  asWritten[equations_Hold, goals_Hold, asks_] := Module[{listed, fixed, premise, goal, evaluated, variables, body},
    (* An assumption "name == value" fixes the name as a definition does, so it is bound with them. Left as a condition, it would come
       too late for a derivative of the name, which would then be taken to be 0. *)
    fixed = Hold /@ eqRules[[All, 1]];
    listed = Join[defs, Hold @@ eqRules];
    premise = Join[DeleteCases[given, HoldPattern[Equal[s_, _]] /; MemberQ[fixed, Hold[s]]], equations];
    goal = goals;
    If[! FreeQ[{listed, premise, goal}, _Real | NIntegrate | NSum | NProduct | N] ||
        ! FreeQ[{listed, premise, goal}, e_ /; isIndexed[e]], Return[None, Module]];
    goal = Replace[goal, Hold[first_, more__] :> Hold[And[first, more]]];
    If[asks === Resolve,
      evaluated = Quiet@within[List @@ (Function[e, e, HoldAll] /@ Nest[# /. List @@ listed &, Join[premise, goals], Length[listed]]), 8, $Aborted];
      If[! ListQ[evaluated] || ! FreeQ[evaluated, e_ /; MatchQ[e, _FourierTransform | _LaplaceTransform] || unknownQ[e]], Return[None, Module]];
      variables = varsOf[evaluated]];
    If[Length[premise] > 1, premise = Replace[premise, Hold[p__] :> Hold[And[p]]]];
    body = Which[
      asks === Resolve,
      With[{v = variables}, If[Length[premise] == 0,
        Replace[Join[Hold[v], goal], Hold[u_, g_] :> Hold[Resolve[ForAll[u, g]]]],
        Replace[Join[Hold[v], premise, goal], Hold[u_, p_, g_] :> Hold[Resolve[ForAll[u, p, g]]]]]],
      Length[premise] == 0,
      Replace[goal, Hold[g_] :> Hold[FullSimplify[g]]],
      (* An integral or a sum is worked out before FullSimplify is called, so the conditions must be in force around it. *)
      ! FreeQ[{listed, goal}, Integrate | Sum | Product | Limit | Series],
      Replace[Join[premise, goal], Hold[p_, g_] :> Hold[Assuming[p, FullSimplify[g]]]],
      True,
      Replace[Join[goal, premise], Hold[g_, p_] :> Hold[FullSimplify[g, p]]]];
    body = bind[listed, body];
    If[body === None, None, {worded[body], body}]];
  (* The listed definitions bound by With around a body, outermost those that others use. None where one can't be bound. *)
  bind[listed_Hold, body_Hold] := Module[{bound, levels, inside = body, binds, label},
    If[! AllTrue[Range[Length[listed]], MatchQ[Extract[listed, {#}, HoldComplete], HoldComplete[(s_ /; Head[Unevaluated[s]] === symHead) :> _]] &],
      Return[None, Module]];
    bound = Table[Extract[listed, {i, 1}], {i, Length[listed]}];
    levels = Table[1, {Length[listed]}];
    Do[levels = Table[1 + Max[0, Pick[levels, Table[i =!= j && ! FreeQ[Extract[listed, {i, 2}, HoldComplete], bound[[j]]], {j, Length[bound]}]]],
      {i, Length[listed]}], {Length[listed]}];
    Do[
      binds = Join @@ Table[Replace[Extract[listed, {i}, HoldComplete], HoldComplete[s_ :> value_] :> Hold[s = value]],
        {i, Flatten[Position[levels, label]]}];
      inside = Replace[Join[binds, inside], Hold[b__, last_] :> Hold[With[{b}, last]]],
      {label, Max[0, levels], 1, -1}];
    inside];
  (* A statement as text. A subscripted name went under a symbol of its own; it is shown as its letters, w0 for Subscript[w, 0]. *)
  worded[body_Hold] := With[{names = Cases[atoms, (sub_Subscript -> fresh_) :> (ToString[fresh] -> StringJoin[ToString /@ (List @@ sub)])]},
    StringReplace[StringTake[Replace[body, Hold[x_] :> ToString[Unevaluated[x], InputForm]], UpTo[6000]],
      Reverse@SortBy[names, StringLength[First[#]] &]]];
  shownText[held_Hold] := StringTake[Replace[named[held], Hold[x_] :> ToString[Unevaluated[x], InputForm]], UpTo[6000]];

  (* === Engine A: Symbolic Non-Commuting Operator Algebra & Truncated Fock-Space Check === *)
  checkNonCommutative[full_Hold, isEquation_, tolerance_, plainAnswer_, proved_, refuted_, start_, ownLabel_] := Module[
    {ncRaw, lhsRaw, rhsRaw, expandCC, opAtoms = {}, collectOps, isOpExprQ, opKey, opLessQ,
     addTerm, mulNF, powNF, adjNF, formatWord, formatNF,
     ncExpand, canonAdjoint, adjRules = {}, binRules = {}, quadRules = {}, prodRules = {},
     extractRules, rewriteOne, toNormalForm, nf, lhsNF, rhsNF, isZeroNF, formatNFTeX,
     scalarVars, scalarOKQ, scalarDraw, checkFreeCE, checkCommutes, hasExpOp, bosonicPair, fockCheck,
     nfDiff, nonZeroCoeff, ratioCheck, freeAlgQ, diag = <||>, cond = <||>,
     a, b, f, k, ka, kb, op, term, trial, attempt, w, r, x, p},
    expandCC[e_] := e //. {
      HoldPattern[Commutator[a_, b_]] :> a ** b - b ** a,
      HoldPattern[Anticommutator[a_, b_]] :> a ** b + b ** a};
    ncRaw = expandCC[full];
    (* Identify operator atoms appearing directly inside NonCommutativeMultiply or as adjoints in NC context. *)
    collectOps[e_] := Module[{acc = {}},
      Scan[
        Function[prod,
          Scan[
            Function[fac,
              Replace[fac, {
                _Plus :> Null,
                _Times :> Null,
                HoldPattern[Power[base_, _Integer?NonNegative]] :>
                  If[isName[base] && ! MemberQ[varsOf[scalarAssumParts], base], AppendTo[acc, base]],
                HoldPattern[ConjugateTranspose[base_] | Transpose[base_]] :>
                  If[isName[base], AppendTo[acc, base]],
                f_ /; isName[f] :>
                  If[! MemberQ[domainNames, f], AppendTo[acc, f]],
                _ :> Null}]],
            List @@ prod]],
        Cases[{e}, _NonCommutativeMultiply, {0, Infinity}]];
      Scan[
        Function[adj,
          With[{base = First[adj]},
            If[isName[base] && ! MemberQ[varsOf[scalarAssumParts], base], AppendTo[acc, base]]]],
        Cases[{e}, _ConjugateTranspose | _Transpose, {0, Infinity}]];
      DeleteDuplicates[acc]];
    opAtoms = DeleteDuplicates@Join[collectOps[ncRaw], collectOps[expandCC[matAssumParts]]];
    (* Also capture single-symbol operators on RHS of Lie product rules like sx ** sy == I sz (never commutators like [x,p]==I hbar). *)
    Do[
      With[{eq = expandCC[a]},
        If[MatchQ[eq, HoldPattern[Equal[_, _]]] && MatchQ[First[eq], _NonCommutativeMultiply] && FreeQ[First[eq], Plus],
          With[{rhsA = Last[eq]},
            Module[{cand},
              cand = Cases[{rhsA}, sym_ /; isName[sym] && ! MemberQ[domainNames, sym] && ! MemberQ[varsOf[scalarAssumParts], sym] && FreeQ[rhsA, Conjugate[sym]], {0, Infinity}];
              If[Length[cand] == 1 && ! MemberQ[opAtoms, First[cand]], AppendTo[opAtoms, First[cand]]]]]]],
      {a, matAssumParts}];
    (* Exclude symbols explicitly declared as scalars or used inside scalar Conjugate[s]. *)
    Module[{explicitScalars},
      explicitScalars = DeleteDuplicates@Join[
        varsOf[scalarAssumParts],
        Cases[{ncRaw, matAssumParts}, Conjugate[s_ /; isName[s]] :> s, {0, Infinity}]];
      opAtoms = Select[opAtoms, ! MemberQ[explicitScalars, #] &]];
    isOpExprQ[e_] := ! FreeQ[e, ncProd | NonCommutativeMultiply | Commutator | Anticommutator] ||
      (opAtoms =!= {} && ! FreeQ[e, Alternatives @@ opAtoms]);
    opKey[ConjugateTranspose[x_]] := {ToString[named[x]], 0};
    opKey[Transpose[x_]] := {ToString[named[x]], 0};
    opKey[x_] := {ToString[named[x]], 1};
    opLessQ[a_, b_] := Order[opKey[a], opKey[b]] === 1;
    canonAdjoint[e_] := e //. adjRules;
    (* Expand an expression into an Association mapping word (ncProd[...]) -> scalar coefficient.
       Wrapping words in ncProd avoids WL's KeyDrop/Lookup treating a List key as a list of keys. *)
    addTerm[assoc_, word_ncProd, coeff_] := Module[{c = coeff, res = assoc},
      If[c === 0 || c === 0., Return[res, Module]];
      If[KeyExistsQ[res, word],
        With[{sum = res[word] + c}, If[sum === 0 || sum === 0., KeyDropFrom[res, word], res[word] = sum]],
        res[word] = c];
      res];
    mulNF[a_Association, b_Association] := Module[{res = <||>},
      Do[
        Do[
          res = addTerm[res, Join[ka, kb], a[ka] * b[kb]],
          {kb, Keys[b]}],
        {ka, Keys[a]}];
      res];
    powNF[a_Association, k_Integer] := Which[
      k == 0, <|ncProd[] -> 1|>,
      k == 1, a,
      k <= 12, Nest[mulNF[#, a] &, a, k - 1],
      True, $Failed];
    adjNF[head_, a_Association] := Module[{res = <||>},
      Do[
        With[{coeff = If[head === ConjugateTranspose, Conjugate[a[w]], a[w]],
              rev = ncProd @@ Reverse[Map[
                Which[
                  MatchQ[#, head[x_]], First[#],
                  MatchQ[#, (ConjugateTranspose | Transpose)[x_]] && head === ConjugateTranspose, #,
                  True, head[#]] &,
                List @@ w]]},
          res = addTerm[res, rev /. adjRules, coeff]],
        {w, Keys[a]}];
      res];
    ncExpand[e_] := Which[
      e === 0 || e === 0., <||>,
      NumericQ[e] || ! isOpExprQ[e], <|ncProd[] -> e|>,
      isName[e] && MemberQ[opAtoms, e], <|ncProd[e] -> 1|>,
      Head[e] === ConjugateTranspose && Length[e] == 1,
        With[{inner = ncExpand[First[e]]}, If[AssociationQ[inner], adjNF[ConjugateTranspose, inner], $Failed]],
      Head[e] === Transpose && Length[e] == 1,
        With[{inner = ncExpand[First[e]]}, If[AssociationQ[inner], adjNF[Transpose, inner], $Failed]],
      Head[e] === Plus,
        Module[{res = <||>, sub},
          Do[
            sub = ncExpand[term];
            If[! AssociationQ[sub], Return[$Failed, Module]];
            Do[res = addTerm[res, k, sub[k]], {k, Keys[sub]}],
            {term, List @@ e}];
          res],
      Head[e] === Times,
        Module[{scalars = {}, ops = {}, res, sub},
          Do[If[isOpExprQ[f], AppendTo[ops, f], AppendTo[scalars, f]], {f, List @@ e}];
          If[Length[ops] == 0, <|ncProd[] -> (Times @@ scalars)|>,
            res = ncExpand[First[ops]];
            If[! AssociationQ[res], Return[$Failed, Module]];
            Do[
              sub = ncExpand[op];
              If[! AssociationQ[sub], Return[$Failed, Module]];
              res = mulNF[res, sub],
              {op, Rest[ops]}];
            With[{sc = Times @@ scalars},
              Map[sc * # &, res]]]],
      Head[e] === NonCommutativeMultiply,
        Module[{res = <|ncProd[] -> 1|>, sub},
          Do[
            sub = ncExpand[f];
            If[! AssociationQ[sub], Return[$Failed, Module]];
            res = mulNF[res, sub],
            {f, List @@ e}];
          res],
      Head[e] === Power && Length[e] == 2 && IntegerQ[e[[2]]] && e[[2]] >= 0 && e[[2]] <= 12,
        With[{base = ncExpand[e[[1]]]}, If[AssociationQ[base], powNF[base, e[[2]]], $Failed]],
      Head[e] === MatrixPower && Length[e] == 2 && IntegerQ[e[[2]]] && e[[2]] >= 0 && e[[2]] <= 12,
        With[{base = ncExpand[e[[1]]]}, If[AssociationQ[base], powNF[base, e[[2]]], $Failed]],
      Head[e] === IdentityMatrix, <|ncProd[] -> 1|>,
      True, $Failed];
    (* Extract adjoint, commutator, anticommutator, commuting, quadratic, and product rewrite rules. *)
    extractRules[] := Module[{lhs, rhs, d, words, keys, w1, w2, c1, c2, rhsNF, r},
      Do[
        With[{p = expandCC[a]},
          Replace[p, {
            quodMatProp["hermitian", s_ /; isName[s]] :> AppendTo[adjRules, ConjugateTranspose[s] -> s],
            quodMatProp["antihermitian", s_ /; isName[s]] :> AppendTo[adjRules, ConjugateTranspose[s] -> -s],
            quodMatProp["symmetric", s_ /; isName[s]] :> AppendTo[adjRules, Transpose[s] -> s],
            quodMatProp["antisymmetric", s_ /; isName[s]] :> AppendTo[adjRules, Transpose[s] -> -s],
            HoldPattern[Equal[ConjugateTranspose[s_ /; isName[s]], s_]] :> AppendTo[adjRules, ConjugateTranspose[s] -> s],
            HoldPattern[Equal[s_ /; isName[s], ConjugateTranspose[s_]]] :> AppendTo[adjRules, ConjugateTranspose[s] -> s],
            HoldPattern[Equal[Transpose[s_ /; isName[s]], s_]] :> AppendTo[adjRules, Transpose[s] -> s],
            HoldPattern[Equal[s_ /; isName[s], Transpose[s_]]] :> AppendTo[adjRules, Transpose[s] -> s],
            _ :> Null}]],
        {a, matAssumParts}];
      adjRules = DeleteDuplicates[adjRules];
      Do[
        With[{p = expandCC[a]},
          If[MatchQ[p, HoldPattern[Equal[_, _]]] && ! MatchQ[p, HoldPattern[Equal[(ConjugateTranspose | Transpose)[_], _]]] &&
             ! MatchQ[p, HoldPattern[Equal[_, (ConjugateTranspose | Transpose)[_]]]],
            lhs = ncExpand[p[[1]]];
            rhs = ncExpand[p[[2]]];
            If[AssociationQ[lhs] && AssociationQ[rhs],
              d = Merge[{lhs, Map[-# &, rhs]}, Total];
              d = Select[d, # =!= 0 && # =!= 0. &];
              keys = Keys[d];
              Which[
                (* Quadratic relation: op^2 == lower degree *)
                Length[Select[keys, Length[#] == 2 &]] == 1 && AllTrue[Select[keys, Length[#] != 2 &], Length[#] <= 1 &],
                  With[{w = First@Select[keys, Length[#] == 2 &]},
                    With[{c = d[w]},
                      rhsNF = Map[-# / c &, KeyDrop[d, w]];
                      If[w[[1]] === w[[2]],
                        AppendTo[quadRules, w -> rhsNF],
                        AppendTo[prodRules, w -> rhsNF]]]],
                (* Commutator / Anticommutator / Commuting: c1*(a,b) + c2*(b,a) == lower degree *)
                Length[Select[keys, Length[#] == 2 &]] == 2,
                  With[{twos = Select[keys, Length[#] == 2 &]},
                    {w1, w2} = twos;
                    If[Length[w1] == 2 && Length[w2] == 2 && w1 === Reverse[w2],
                      {c1, c2} = {d[w1], d[w2]};
                      With[{hi = If[opLessQ[w1[[1]], w2[[1]]], w2, w1],
                            lo = If[opLessQ[w1[[1]], w2[[1]]], w1, w2]},
                        With[{chi = d[hi], clo = d[lo]},
                          If[NumericQ[chi] && chi != 0,
                            rhsNF = Join[<|lo -> -clo / chi|>, Map[-# / chi &, KeyDrop[d, twos]]];
                            AppendTo[binRules, hi -> rhsNF]]]]]],
                True, Null]]]],
        {a, matAssumParts}];
      (* Keep unique rule per LHS word, preferring simpler (shorter) RHS rules. *)
      quadRules = DeleteDuplicatesBy[quadRules, First];
      prodRules = DeleteDuplicatesBy[prodRules, First];
      binRules = DeleteDuplicatesBy[binRules, First]];
    (* Apply normal-ordering rewrite rules until convergence or iteration/size limit. *)
    toNormalForm[expr_Association] := Module[{cur = expr, allRules, iter = 0, changed = True, next, w, coeff, matched, pos, lhsW, rhsNF, pref, suff, newW, k, leafTotal},
      allRules = Join[quadRules, prodRules, binRules];
      If[allRules === {}, Return[cur, Module]];
      within[
        While[changed && iter < 250,
          iter++;
          changed = False;
          next = <||>;
          leafTotal = 0;
          Do[
            coeff = cur[w];
            If[coeff === 0 || coeff === 0., Continue[]];
            matched = False;
            If[Length[w] >= 2,
              Do[
                lhsW = First[r];
                pos = SequencePosition[List @@ w, List @@ lhsW, 1];
                If[pos =!= {},
                  {pref, suff} = {Take[w, pos[[1, 1]] - 1], Drop[w, pos[[1, 2]]]};
                  rhsNF = Last[r];
                  If[rhsNF === <||>,
                    Null,
                    Do[
                      newW = Join[pref, k, suff];
                      next = addTerm[next, newW, coeff * rhsNF[k]],
                      {k, Keys[rhsNF]}]];
                  matched = True;
                  changed = True;
                  Break[]],
                {r, allRules}]];
            If[! matched, next = addTerm[next, w, coeff]],
            {w, Keys[cur]}];
          (* Simplify scalar coefficients periodically to cancel zeros early. *)
          cur = Select[Map[Quiet@Simplify[#, scalarAssum] &, next], # =!= 0 && # =!= 0. &];
          If[Length[cur] > 400, Return[$Aborted, Module]]];
        cur, 5, $Aborted]];
    formatWord[ncProd[]] := 1;
    formatWord[ncProd[x_]] := x;
    formatWord[w_ncProd] := NonCommutativeMultiply @@ w;
    formatNF[assoc_Association] := If[assoc === <||>, 0,
      Total[Table[assoc[w] * formatWord[w], {w, SortBy[Keys[assoc], {Length, opKey /@ (List @@ #) &}]}]]];
    (* Check if bosonic CCR + MatrixExp -> run truncated Fock-space numerical test. *)
    hasExpOp = ! FreeQ[ncRaw, MatrixExp] || (! FreeQ[ncRaw, Exp] && AnyTrue[Cases[ncRaw, Exp[arg_] :> arg, {0, Infinity}], isOpExprQ]);
    bosonicPair = None;
    If[hasExpOp,
      Do[
        With[{p = expandCC[a]},
          If[MatchQ[p, HoldPattern[Equal[_, _]]],
            With[{l = ncExpand[p[[1]]], r = ncExpand[p[[2]]]},
              If[AssociationQ[l] && AssociationQ[r],
                With[{d = Select[Merge[{l, Map[-# &, r]}, Total], # =!= 0 &]},
                  With[{twos = Select[Keys[d], Length[#] == 2 &], const = Lookup[d, ncProd[], 0]},
                    If[Length[twos] == 2 && twos[[1]] === Reverse[twos[[2]]] && d[twos[[1]]] === -d[twos[[2]]] && const =!= 0,
                      With[{wA = twos[[1]]},
                        (* Identify {a, adag} with a*adag - adag*a == c *)
                        If[MatchQ[wA, ncProd[x_, ConjugateTranspose[x_]]] && d[wA] == -const, bosonicPair = {wA[[1]], wA[[2]], 1},
                        If[MatchQ[wA, ncProd[ConjugateTranspose[x_], x_]] && d[wA] == const, bosonicPair = {wA[[2]], wA[[1]], 1}]]]]]]]]]],
        {a, matAssumParts}]];
    fockCheck[] := Module[{nDim = 18, aMat, adagMat, idMat, sVars, ok = 0, badCE = None, evalFock, pt, lv, rv, err, size, subL, subR},
      aMat = Table[If[j == i + 1, Sqrt[N[i]], 0.], {i, nDim}, {j, nDim}];
      adagMat = ConjugateTranspose[aMat];
      idMat = IdentityMatrix[nDim];
      sVars = Complement[varsOf[{ncRaw, scalarAssumParts}], opAtoms];
      evalFock[e_, sRules_] := Which[
        e === bosonicPair[[1]], aMat,
        e === bosonicPair[[2]], adagMat,
        NumericQ[e], N[e] * idMat,
        isName[e] && MemberQ[sVars, e], N[e /. sRules] * idMat,
        Head[e] === Conjugate, N[e /. sRules] * idMat,
        Head[e] === ConjugateTranspose && Length[e] == 1, ConjugateTranspose[evalFock[First[e], sRules]],
        Head[e] === Transpose && Length[e] == 1, Transpose[evalFock[First[e], sRules]],
        Head[e] === Plus, Total[evalFock[#, sRules] & /@ List @@ e],
        Head[e] === Times,
          Module[{res = idMat, f},
            Do[
              f = evalFock[term, sRules];
              If[! MatrixQ[f], Return[$Failed, Module]];
              res = res . f,
              {term, List @@ e}];
            res],
        Head[e] === NonCommutativeMultiply,
          Module[{res = idMat, f},
            Do[
              f = evalFock[term, sRules];
              If[! MatrixQ[f], Return[$Failed, Module]];
              res = res . f,
              {term, List @@ e}];
            res],
        Head[e] === MatrixExp || Head[e] === Exp,
          With[{arg = evalFock[First[e], sRules]}, If[MatrixQ[arg], Quiet@MatrixExp[arg], $Failed]],
        Head[e] === Power && Length[e] == 2 && IntegerQ[e[[2]]] && e[[2]] >= 0,
          With[{arg = evalFock[e[[1]], sRules]}, If[MatrixQ[arg], MatrixPower[arg, e[[2]]], $Failed]],
        True, $Failed];
      within[
        Do[
          pt = (# -> With[{r = RandomReal[{0.1, 0.35}], th = RandomReal[{-Pi, Pi}]},
            If[TrueQ[Quiet@Simplify[Element[#, Reals], scalarAssum]], r * RandomChoice[{-1, 1}], r * Exp[I th]]]) & /@ sVars;
          If[Quiet[scalarAssum /. pt] === False, Continue[]];
          lv = evalFock[ncRaw[[1]], pt];
          rv = evalFock[ncRaw[[2]], pt];
          If[! MatrixQ[lv] || ! MatrixQ[rv], Return[plainAnswer["INCONCLUSIVE", <||>], Module]];
          subL = lv[[1 ;; 4, 1 ;; 4]];
          subR = rv[[1 ;; 4, 1 ;; 4]];
          err = Max[Abs[Flatten[subL - subR]]];
          size = Max[1., Max[Abs[Flatten[subL]]], Max[Abs[Flatten[subR]]]];
          If[NumericQ[err] && err <= 10^-8 * size,
            ok++,
            badCE = <|"at" -> StringRiffle[text /@ pt, ", "],
                      "leftValue" -> text[Round[subL[[1 ;; 2, 1 ;; 2]], 10^-6]],
                      "rightValue" -> text[Round[subR[[1 ;; 2, 1 ;; 2]], 10^-6]]|>;
            Break[]],
          {trial, 4}],
        8, Null];
      Which[
        badCE =!= None, plainAnswer["COUNTEREXAMPLE", badCE],
        ok > 0, plainAnswer["NUMERIC_OK", <|"points" -> ok, "domainKind" -> "operators", "only" -> ""|>],
        True, plainAnswer["INCONCLUSIVE", <||>]]];

    If[isEquation && hasExpOp && bosonicPair =!= None,
      Return[fockCheck[], Module]];
    If[! isEquation, Return[plainAnswer["INCONCLUSIVE", <||>], Module]];
    If[full[[{1}]] === full[[{2}]], Return[plainAnswer["SAME_TEXT", <||>], Module]];

    extractRules[];
    lhsNF = ncExpand[ncRaw[[1]]];
    rhsNF = ncExpand[ncRaw[[2]]];
    If[! AssociationQ[lhsNF] || ! AssociationQ[rhsNF], Return[plainAnswer["INCONCLUSIVE", <||>], Module]];
    lhsNF = toNormalForm[lhsNF];
    rhsNF = toNormalForm[rhsNF];
    If[lhsNF === $Aborted || rhsNF === $Aborted, Return[plainAnswer["TIMEOUT", <||>], Module]];
    nfDiff = Select[Merge[{lhsNF, Map[-# &, rhsNF]}, Total], # =!= 0 && # =!= 0. &];
    nfDiff = Select[Map[Quiet@within[FullSimplify[#, scalarAssum], 2, #] &, nfDiff], # =!= 0 && # =!= 0. &];
    If[nfDiff === <||>, Return[proved[], Module]];

    (* Check if lhsNF == c * rhsNF for a constant scalar ratio (e.g. sign flip -1 or factor 2). *)
    If[rhsNF =!= <||> && Keys[lhsNF] === Keys[rhsNF],
      With[{ratios = DeleteDuplicates@Table[Quiet@within[FullSimplify[lhsNF[k]/rhsNF[k], scalarAssum], 1, $Aborted], {k, Keys[lhsNF]}]},
        If[Length[ratios] == 1 && ratios[[1]] =!= $Aborted && NumericQ[ratios[[1]]] && ratios[[1]] != 0 && ratios[[1]] != 1,
          diag = <|"relation" -> "ratio", "factor" -> text[ratios[[1]]], "factorTeX" -> tex[ratios[[1]]]|>]]];

    (* Free-algebra counterexample & commutativity check when no operator relations were given. *)
    freeAlgQ = quadRules === {} && prodRules === {} && binRules === {};
    If[freeAlgQ && Length[opAtoms] >= 2,
      (* Check if treating all operators as commuting scalars makes the identity hold. *)
      With[{commDiff = Quiet@within[FullSimplify[(ncRaw[[1]] - ncRaw[[2]]) /. NonCommutativeMultiply -> Times, scalarAssum], 2, $Aborted]},
        If[TrueQ[commDiff === 0],
          With[{pair = Take[opAtoms, 2]},
            cond = <|"condition" -> text[pair[[1]] ** pair[[2]] == pair[[2]] ** pair[[1]]],
                     "conditionTeX" -> tex[pair[[1]] ** pair[[2]] == pair[[2]] ** pair[[1]]],
                     "conditionProved" -> True|>]]];
      (* Try small integer 2x2 matrices to produce a concrete counterexample. *)
      With[{ceHit = Module[{mRules, sVars, sRules, evalM, lv, rv, foundCE = None},
        sVars = Complement[varsOf[{ncRaw, scalarAssumParts}], opAtoms];
        evalM[e_] := e /. {
          NonCommutativeMultiply -> Dot,
          IdentityMatrix -> IdentityMatrix,
          ConjugateTranspose -> ConjugateTranspose,
          Transpose -> Transpose} /. mRules /. sRules;
        sRules = (# -> RandomInteger[{1, 4}]) & /@ sVars;
        Do[
          mRules = (# -> RandomInteger[{-2, 2}, {2, 2}]) & /@ opAtoms;
          lv = Quiet[evalM[ncRaw[[1]]]];
          rv = Quiet[evalM[ncRaw[[2]]]];
          If[MatrixQ[lv] && MatrixQ[rv] && lv =!= rv,
            foundCE = plainAnswer["COUNTEREXAMPLE", Join[<|
              "at" -> StringRiffle[text /@ mRules, ", "],
              "leftValue" -> text[lv],
              "rightValue" -> text[rv],
              "usedLeft" -> text[formatNF[lhsNF]],
              "usedRight" -> text[formatNF[rhsNF]]|>, diag, cond]];
            Break[]],
          {attempt, 12}];
        foundCE]},
        If[ceHit =!= None, Return[ceHit, Module]]]];

    (* Non-zero normal form under CCR/CAR/Lie rules: confirm at least one coefficient isn't identically zero. *)
    scalarVars = Complement[varsOf[Values[nfDiff]], opAtoms];
    nonZeroCoeff = AnyTrue[Values[nfDiff],
      Function[c,
        If[NumericQ[c], c != 0,
          With[{v = Quiet[N[c /. ((# -> RandomReal[{0.4, 2.3}]) & /@ scalarVars)]]},
            NumericQ[v] && Abs[v] > 10^-8]]]];
    If[nonZeroCoeff,
      plainAnswer["COUNTEREXAMPLE", Join[<|
        "at" -> "",
        "leftValue" -> text[formatNF[lhsNF]],
        "rightValue" -> text[formatNF[rhsNF]],
        "usedLeft" -> text[formatNF[lhsNF]],
        "usedRight" -> text[formatNF[rhsNF]]|>, diag, cond]],
      plainAnswer["INCONCLUSIVE", <||>]]];

  (* === Engine B: Symbolic Matrix Simplification & Class-Aware Randomized Matrix Testing === *)
  checkMatrix[full_Hold, isEquation_, tolerance_, plainAnswer_, proved_, refuted_, start_] := Module[
    {matSyms = {}, vecSyms = {}, colVecSyms = {}, matProps = <||>, matField = <||>, matDims = <||>,
     dimSyms = {}, dimRules = {}, addProp, addField, setDim, unify, findRoot, dsuParent = <||>,
     commPairs = {}, allExprs, inferSpecs, symNorm, tensorAssum, symPass,
     extractDimConstraints, dimAssumParts, chooseSizes, drawRaw, drawMatrix, drawVector, drawTrialValues,
     evalMat, squeeze1, matPropNumericQ, evalClaimMat, compareMat, runTrials,
     diagnoseMat, probeMissing, trialCount, sizesLabel, badInfo = None,
     allDimKeys, hasRect = False, symCheck, lhsRaw, rhsRaw, rhsNorm, lhsNorm, trDiff,
     scalarVars, scalarOKQ, drawScalar, allReal = False,
     dimClasses, dimBase = {}, dimTable, linkedSizes, satisfied, holdsAt, sameValue, drawFixed, spaceOf, adjust,
     hasAvg = ! FreeQ[full, avgOf], random = {}, apartBy = {}, findRandom, noRandom = False, scalarLike, spread, settle, settled, meanOf, meanRules,
     separate, avgProof, avgModel, averaged, randomIn, pinned = {}, flat = False, possible,
     p, s, v, e, arg, i, j, k, n},
    addProp[s_, p_] := (matProps[s] = DeleteDuplicates@Append[Lookup[matProps, s, {}], p]);
    addField[s_, f_] := If[! KeyExistsQ[matField, s] || matField[s] === "untyped", matField[s] = f];
    findRoot[x_] := Module[{r = x}, While[KeyExistsQ[dsuParent, r] && dsuParent[r] =!= r, r = dsuParent[r]]; r];
    unify[a_, b_] := Module[{ra = findRoot[a], rb = findRoot[b]},
      If[ra === rb, Return[True, Module]];
      If[IntegerQ[ra] && IntegerQ[rb], Return[False, Module]];
      Which[
        IntegerQ[ra], dsuParent[rb] = ra,
        IntegerQ[rb], dsuParent[ra] = rb,
        True, dsuParent[ra] = rb];
      True];
    setDim[s_, r_, c_] := Module[{ok = True},
      If[! KeyExistsQ[matDims, s],
        matDims[s] = {r, c},
        ok = unify[matDims[s][[1]], r] && unify[matDims[s][[2]], c]];
      ok];
    allExprs = Join[List @@ full, matAssumParts, If[hasAvg, Select[avgParts, ! FreeQ[#, avgOf] &], {}]];
    (* Extract explicit Matrix/Vector declarations and properties. *)
    inferSpecs[] := Module[{shapeOk = True, exprShape, freshDim, nFresh = 0, usedAsCol = {}},
      freshDim[] := (nFresh++; Module[{dm}, AppendTo[madeSizes, dm]; dm]);
      (* First pass: explicit declarations in assumptions *)
      Do[
        Replace[p, {
          HoldPattern[Element[lhs_, spec_Matrices]] :>
            With[{syms = Cases[If[Head[lhs] === Alternatives || Head[lhs] === List, List @@ lhs, {lhs}], s_ /; isName[s]]},
              With[{dims = First[spec],
                    fld = If[Length[spec] >= 2, Switch[spec[[2]], Reals, "real", Complexes, "complex", _, "untyped"], "untyped"],
                    symTag = If[Length[spec] >= 3, spec[[3]], None]},
                Do[
                  AppendTo[matSyms, s];
                  If[ListQ[dims] && Length[dims] == 2,
                    If[! setDim[s, dims[[1]], dims[[2]]], shapeOk = False]];
                  addField[s, fld];
                  Switch[symTag,
                    _Symmetric, addProp[s, "symmetric"],
                    _Antisymmetric, addProp[s, "antisymmetric"],
                    _Hermitian, addProp[s, "hermitian"],
                    _, Null],
                  {s, syms}]]],
          HoldPattern[Element[lhs_, spec_Vectors]] :>
            With[{syms = Cases[If[Head[lhs] === Alternatives || Head[lhs] === List, List @@ lhs, {lhs}], s_ /; isName[s]]},
              With[{dim = First[spec],
                    fld = If[Length[spec] >= 2, Switch[spec[[2]], Reals, "real", Complexes, "complex", _, "untyped"], "untyped"]},
                Do[
                  AppendTo[vecSyms, s];
                  If[! setDim[s, dim, 1], shapeOk = False];
                  addField[s, fld],
                  {s, syms}]]],
          quodMatProp[prop_, s_ /; isName[s]] :> (
            AppendTo[matSyms, s]; addProp[s, prop];
            addField[s, "untyped"]),
          HoldPattern[Equal[ConjugateTranspose[s_ /; isName[s]], s_]] :> (AppendTo[matSyms, s]; addProp[s, "hermitian"]),
          HoldPattern[Equal[s_ /; isName[s], ConjugateTranspose[s_]]] :> (AppendTo[matSyms, s]; addProp[s, "hermitian"]),
          HoldPattern[Equal[ConjugateTranspose[s_ /; isName[s]], -s_]] :> (AppendTo[matSyms, s]; addProp[s, "antihermitian"]),
          HoldPattern[Equal[Transpose[s_ /; isName[s]], s_]] :> (AppendTo[matSyms, s]; addProp[s, "symmetric"]),
          HoldPattern[Equal[s_ /; isName[s], Transpose[s_]]] :> (AppendTo[matSyms, s]; addProp[s, "symmetric"]),
          HoldPattern[Equal[Transpose[s_ /; isName[s]], -s_]] :> (AppendTo[matSyms, s]; addProp[s, "antisymmetric"]),
          HoldPattern[Equal[Dot[ConjugateTranspose[s_ /; isName[s]], s_], IdentityMatrix[_]]] :> (AppendTo[matSyms, s]; addProp[s, "unitary"]),
          HoldPattern[Equal[Dot[s_ /; isName[s], ConjugateTranspose[s_]], IdentityMatrix[_]]] :> (AppendTo[matSyms, s]; addProp[s, "unitary"]),
          HoldPattern[Equal[Dot[Transpose[s_ /; isName[s]], s_], IdentityMatrix[_]]] :> (AppendTo[matSyms, s]; addProp[s, "orthogonal"]),
          HoldPattern[Equal[Dot[s_ /; isName[s], Transpose[s_]], IdentityMatrix[_]]] :> (AppendTo[matSyms, s]; addProp[s, "orthogonal"]),
          HoldPattern[Equal[Dot[s_ /; isName[s], s_], s_]] :> (AppendTo[matSyms, s]; addProp[s, "projector"]),
          HoldPattern[Equal[Dot[s_ /; isName[s], s_], IdentityMatrix[_]]] :> (AppendTo[matSyms, s]; addProp[s, "involution"]),
          HoldPattern[Unequal[Det[s_ /; isName[s]], 0]] :> (AppendTo[matSyms, s]; addProp[s, "invertible"]),
          HoldPattern[Equal[Dot[a_ /; isName[a], b_ /; isName[b]], Dot[b_, a_]]] :> (AppendTo[commPairs, {a, b}]; AppendTo[matSyms, a]; AppendTo[matSyms, b]),
          _ :> Null}],
        {p, matAssumParts}];
      (* Detect vectors used with Transpose[v] or ConjugateTranspose[v] -> always column vectors {n, 1}. *)
      usedAsCol = Cases[allExprs, (Transpose | ConjugateTranspose)[s_ /; isName[s]] /; MemberQ[vecSyms, s] :> s, {0, Infinity}];
      colVecSyms = DeleteDuplicates@Join[vecSyms, usedAsCol];
      (* Capture undeclared symbols used directly inside matrix heads (except scalars in Times/Det/Tr). *)
      Module[{scanMat, matHeadOp = {Dot, Transpose, ConjugateTranspose, Inverse, PseudoInverse, MatrixExp, MatrixLog, MatrixPower, KroneckerProduct, Eigenvalues, Tr, Det, quodMatProp}},
        scanMat[e_] := Replace[e, {
          (Dot | Transpose | ConjugateTranspose | Inverse | PseudoInverse | MatrixExp | MatrixLog | KroneckerProduct | Eigenvalues | Tr | Det)[args___] :>
            Scan[Function[arg, If[isName[arg] && ! MemberQ[domainNames, arg] && ! MemberQ[vecSyms, arg] && ! MemberQ[varsOf[scalarAssumParts], arg], AppendTo[matSyms, arg]]; scanMat[arg]], {args}],
          MatrixPower[base_, _] :> (
            If[isName[base] && ! MemberQ[domainNames, base] && ! MemberQ[vecSyms, base], AppendTo[matSyms, base]]; scanMat[base]),
          quodMatProp[_, arg_] :> (
            If[isName[arg] && ! MemberQ[vecSyms, arg], AppendTo[matSyms, arg]]; scanMat[arg]),
          (Plus | Times | Equal | Unequal | Less | LessEqual | Greater | GreaterEqual | And | Or | Not | avgOf)[args___] :>
            Scan[scanMat, {args}],
          Power[base_, _] :> scanMat[base],
          _ :> Null}];
        Scan[scanMat, allExprs]];
      matSyms = DeleteDuplicates@Select[matSyms, ! MemberQ[vecSyms, #] &];
      (* Exclude dimension symbols referenced inside Matrices[{r, c}] or IdentityMatrix[n]. *)
      dimSyms = DeleteDuplicates@Join[
        Cases[matAssumParts, HoldPattern[Element[_, Matrices[{r_, c_}, ___]]] :> Select[{r, c}, isName], {0, Infinity}] // Flatten,
        Cases[matAssumParts, HoldPattern[Element[_, Vectors[d_, ___]]] :> Select[{d}, isName], {0, Infinity}] // Flatten,
        Cases[allExprs, IdentityMatrix[d_ /; isName[d]] :> d, {0, Infinity}]];
      matSyms = Complement[matSyms, dimSyms];
      (* Unify shapes recursively across expressions. *)
      Module[{defaultDim = freshDim[]},
        Do[
          If[! KeyExistsQ[matDims, s], matDims[s] = {defaultDim, defaultDim}],
          {s, matSyms}];
        Do[
          If[! KeyExistsQ[matDims, v], matDims[v] = {defaultDim, 1}],
          {v, vecSyms}];
        (* Properties requiring squareness *)
        Do[
          If[AnyTrue[{"symmetric", "antisymmetric", "hermitian", "antihermitian", "unitary", "orthogonal", "pd", "psd", "diagonal", "normal", "invertible", "projector", "involution"}, MemberQ[Lookup[matProps, s, {}], #] &],
            If[! unify[matDims[s][[1]], matDims[s][[2]]], shapeOk = False]],
          {s, matSyms}];
        exprShape[e_] := Which[
          NumericQ[e], {},
          isName[e] && KeyExistsQ[matDims, e], matDims[e],
          isName[e], {},
          Head[e] === IdentityMatrix && Length[e] == 1, {First[e], First[e]},
          Head[e] === avgOf, exprShape[First[e]],
          Head[e] === Transpose || Head[e] === ConjugateTranspose,
            With[{sh = exprShape[First[e]]}, If[Length[sh] == 2, Reverse[sh], sh]],
          Head[e] === Inverse || Head[e] === MatrixExp || Head[e] === MatrixLog,
            With[{sh = exprShape[First[e]]},
              If[Length[sh] == 2 && ! unify[sh[[1]], sh[[2]]], shapeOk = False];
              sh],
          Head[e] === MatrixPower && Length[e] == 2,
            With[{sh = exprShape[First[e]]},
              If[Length[sh] == 2 && ! unify[sh[[1]], sh[[2]]], shapeOk = False];
              sh],
          Head[e] === PseudoInverse,
            With[{sh = exprShape[First[e]]}, If[Length[sh] == 2, Reverse[sh], sh]],
          Head[e] === Tr || Head[e] === Det,
            With[{sh = exprShape[First[e]]},
              If[Length[sh] == 2 && ! unify[sh[[1]], sh[[2]]], shapeOk = False];
              {}],
          Head[e] === KroneckerProduct,
            With[{shapes = exprShape /@ List @@ e},
              If[AllTrue[shapes, Length[#] == 2 &], {Times @@ shapes[[All, 1]], Times @@ shapes[[All, 2]]}, {}]],
          Head[e] === Dot,
            Module[{cur = exprShape[First[e]], nxt},
              Do[
                nxt = exprShape[arg];
                Which[
                  cur === {}, cur = nxt,
                  nxt === {}, Null,
                  Length[cur] == 2 && Length[nxt] == 2,
                    If[! unify[cur[[2]], nxt[[1]]], shapeOk = False];
                    cur = {cur[[1]], nxt[[2]]},
                  True, cur = {}],
                {arg, Rest[List @@ e]}];
              cur],
          Head[e] === Plus,
            Module[{cur = {}, nxt},
              Do[
                nxt = exprShape[arg];
                Which[
                  nxt === {}, Null,
                  cur === {}, cur = nxt,
                  Length[cur] == 2 && Length[nxt] == 2,
                    If[! unify[cur[[1]], nxt[[1]]] || ! unify[cur[[2]], nxt[[2]]], shapeOk = False],
                  True, Null],
                {arg, List @@ e}];
              cur],
          Head[e] === Times,
            Module[{cur = {}, nxt},
              Do[
                nxt = exprShape[arg];
                If[Length[nxt] == 2, cur = nxt],
                {arg, List @@ e}];
              cur],
          Head[e] === Power && Length[e] == 2, exprShape[e[[1]]],
          MemberQ[{Greater, GreaterEqual, Less, LessEqual, Equal, Unequal, And, Or, Not}, Head[e]],
            Scan[exprShape, List @@ e]; {},
          True, {}];
        If[isEquation,
          With[{sa = exprShape[full[[1]]], sb = exprShape[full[[2]]]},
            If[Length[sa] == 2 && Length[sb] == 2 && ! (sa === {1, 1} || sb === {1, 1}),
              If[! unify[sa[[1]], sb[[1]]] || ! unify[sa[[2]], sb[[2]]], shapeOk = False]]]];
        Do[
          Replace[e, {
            HoldPattern[Equal[a_, b_] | Unequal[a_, b_]] :>
              With[{sa = exprShape[a], sb = exprShape[b]},
                If[Length[sa] == 2 && Length[sb] == 2 && ! (sa === {1, 1} || sb === {1, 1}),
                  If[! unify[sa[[1]], sb[[1]]] || ! unify[sa[[2]], sb[[2]]], shapeOk = False]]],
            quodMatProp[_, a_] :>
              With[{sa = exprShape[a]},
                If[Length[sa] == 2 && ! unify[sa[[1]], sa[[2]]], shapeOk = False]],
            p_ :> exprShape[p]}],
          {e, allExprs}]];
      (* Check explicit scalar equality constraints like n == 2 *)
      dimAssumParts = Select[scalarAssumParts, ! FreeQ[#, Alternatives @@ dimSyms] &];
      (* Default field if untyped *)
      Do[addField[s, "untyped"], {s, Join[matSyms, vecSyms]}];
      shapeOk];

    If[! inferSpecs[], Return[plainAnswer["SHAPES", <||>], Module]];
    If[matSyms === {} && vecSyms === {} && dimSyms === {} && ! hasAvg, Return[plainAnswer["INCONCLUSIVE", <||>], Module]];

    (* Canonicalize unconditionally-valid matrix identities for the symbolic pass. *)
    symNorm[expr_] := Module[{selfAdj = {}, res},
      Do[
        With[{ps = Lookup[matProps, s, {}]},
          If[MemberQ[ps, "hermitian"], AppendTo[selfAdj, ConjugateTranspose[s] -> s]];
          If[MemberQ[ps, "antihermitian"], AppendTo[selfAdj, ConjugateTranspose[s] -> -s]];
          If[MemberQ[ps, "symmetric"], AppendTo[selfAdj, Transpose[s] -> s]];
          If[MemberQ[ps, "antisymmetric"], AppendTo[selfAdj, Transpose[s] -> -s]]],
        {s, matSyms}];
      res = expr //. {
        Transpose[Transpose[x_]] :> x,
        ConjugateTranspose[ConjugateTranspose[x_]] :> x,
        Transpose[a_ + b_] :> Transpose[a] + Transpose[b],
        ConjugateTranspose[a_ + b_] :> ConjugateTranspose[a] + ConjugateTranspose[b],
        Transpose[c_?NumericQ * a_] :> c * Transpose[a],
        ConjugateTranspose[c_?NumericQ * a_] :> Conjugate[c] * ConjugateTranspose[a],
        Transpose[Dot[a_, b__]] :> Dot @@ Reverse[Transpose /@ {a, b}],
        ConjugateTranspose[Dot[a_, b__]] :> Dot @@ Reverse[ConjugateTranspose /@ {a, b}],
        Tr[a_ + b_] :> Tr[a] + Tr[b],
        Tr[c_?NumericQ * a_] :> c * Tr[a],
        Tr[Dot[a_, b__]] :> With[{rot = First[SortBy[Table[RotateLeft[{a, b}, k], {k, 0, Length[{a, b}] - 1}], ToString[#, InputForm] &]]},
          Tr[Dot @@ rot] /; rot =!= {a, b}],
        Tr[Transpose[a_]] :> Tr[a],
        Tr[ConjugateTranspose[a_]] :> Conjugate[Tr[a]],
        Det[Transpose[a_]] :> Det[a],
        Det[ConjugateTranspose[a_]] :> Conjugate[Det[a]],
        Inverse[Inverse[a_]] :> a,
        Inverse[Transpose[a_]] :> Transpose[Inverse[a]],
        Inverse[ConjugateTranspose[a_]] :> ConjugateTranspose[Inverse[a]],
        Inverse[IdentityMatrix[n_]] :> IdentityMatrix[n],
        Transpose[IdentityMatrix[n_]] :> IdentityMatrix[n],
        ConjugateTranspose[IdentityMatrix[n_]] :> IdentityMatrix[n],
        Dot[a___, IdentityMatrix[_], b___] :> If[Length[{a, b}] == 1, First[{a, b}], Dot[a, b]] /; Length[{a, b}] >= 1,
        Dot[a_] :> a
        } //. selfAdj;
      res];

    (* === Averages === *)
    If[hasAvg,
      randomIn[x_] := Select[random, ! FreeQ[x, #] &];
      (* Random is what is said to be so, or independent of something, and what an average is taken of when it stands there alone.
         Everything else is fixed. *)
      findRandom[] := Module[{said, alone, loose, inner},
        said = Flatten[Cases[avgParts, (Independent | RandomQuantity)[args___] :> Flatten[{args}], {0, Infinity}]];
        alone = Cases[{List @@ full, avgParts}, avgOf[x_] /; isName[x] :> x, {0, Infinity}];
        random = DeleteDuplicates@Join[Select[said, isName], alone];
        (* One with its definition put in is random through what stands in it. *)
        loose = Complement[Select[said, ! isName[#] &], random];
        Do[If[randomIn[inner] === {}, random = Join[random, Complement[varsOf[inner], dimSyms, Flatten[varsOf /@ DeleteCases[loose, inner]]]]], {inner, loose}];
        Do[If[randomIn[inner] === {}, With[{names = Complement[varsOf[inner], dimSyms]},
            If[Length[names] == 1, random = Join[random, names], noRandom = True]]],
          {inner, Cases[List @@ full, avgOf[x_] :> x, {0, Infinity}]}];
        random = DeleteDuplicates[random];
        (* Each entry says that its groups are independent of each other, all together. *)
        apartBy = Cases[avgParts, Independent[args__] :> DeleteCases[randomIn /@ {args}, {}], {0, Infinity}];
        apartBy = Select[apartBy, Length[#] > 1 && DuplicateFreeQ[Flatten[#]] &]];
      findRandom[];
      If[noRandom, Return[plainAnswer["NOTHING_RANDOM", <||>], Module]];
      averaged[answer_] := Join[answer, <|"randomTeX" -> tex /@ randomIn[List @@ full]|>];

      scalarLike[x_] := Which[
        isName[x], ! MemberQ[matSyms, x] && ! MemberQ[vecSyms, x],
        AtomQ[x], True,
        MemberQ[{Tr, Det}, Head[x]], True,
        MemberQ[{Dot, KroneckerProduct, Transpose, ConjugateTranspose, Inverse, PseudoInverse, MatrixExp, MatrixLog, MatrixPower, IdentityMatrix}, Head[x]], False,
        True, AllTrue[List @@ x, scalarLike]];
      (* Sums and numbers taken out of products, traces and transposes. *)
      spread[x_] := FixedPoint[Expand[symNorm[#] //. {
          (h : Dot | KroneckerProduct)[___, 0, ___] :> 0, (Tr | Transpose | ConjugateTranspose)[0] :> 0,
          (h : Dot | KroneckerProduct)[a___, b_Plus, c___] :> (h[a, #, c] & /@ b),
          (h : Dot | KroneckerProduct)[a___, t_Times, c___] /; AnyTrue[List @@ t, scalarLike] && ! scalarLike[t] :>
            Select[t, scalarLike] h[a, Select[t, ! scalarLike[#] &], c],
          (h : Tr | Transpose)[b_Plus] :> (h /@ b),
          (h : Tr | Transpose)[t_Times] /; AnyTrue[List @@ t, scalarLike] && ! scalarLike[t] :> Select[t, scalarLike] h[Select[t, ! scalarLike[#] &]],
          ConjugateTranspose[t_Times] /; AnyTrue[List @@ t, scalarLike] && ! scalarLike[t] :>
            Conjugate[Select[t, scalarLike]] ConjugateTranspose[Select[t, ! scalarLike[#] &]],
          (h : Transpose | ConjugateTranspose)[k_KroneckerProduct] :> h /@ k}] &, x, 12];
      (* Whether one random quantity is independent of all the others together. *)
      separate[one_, others_] := others === {} || AnyTrue[apartBy, Function[groups,
        With[{at = FirstPosition[groups, one, None, {2}], where = FirstPosition[groups, #, None, {2}] & /@ others},
          at =!= None && FreeQ[where, None] && FreeQ[where[[All, 1]], First[at]]]]];
      (* The average of one term. Factors that don't share anything random or dependent average by themselves, and a random quantity
         that the term is linear in, and that is independent of the rest, is replaced by its mean. *)
      settle[term_] := Module[{bare = term /. meanOf[_] -> 1, fixed, moving, pieces, inside},
        If[randomIn[bare] === {}, Return[term, Module]];
        If[Head[term] === Times,
          fixed = Select[term, randomIn[# /. meanOf[_] -> 1] === {} &];
          moving = Select[List @@ term, randomIn[# /. meanOf[_] -> 1] =!= {} &];
          If[Length[moving] < Length[term], Return[fixed settle[Times @@ moving], Module]];
          (* Independent two by two isn't independent all together, so one entry has to cover everything in the term. Its groups that
             meet in a factor belong together. *)
          pieces = Table[ConnectedComponents[Graph[Range[Length[moving]], UndirectedEdge @@@ Select[Subsets[Range[Length[moving]], {2}],
              Function[pair, AnyTrue[entry, Function[group, AllTrue[pair, Intersection[group, randomIn[moving[[#]] /. meanOf[_] -> 1]] =!= {} &]]]]]]],
            {entry, Select[apartBy, SubsetQ[Flatten[#], randomIn[bare]] &]}];
          pieces = If[pieces === {}, {}, First[MaximalBy[pieces, Length]]];
          If[Length[pieces] > 1, Return[Times @@ (settle[Times @@ moving[[#]]] & /@ pieces), Module]]];
        inside = term;
        Do[With[{others = DeleteCases[randomIn[bare], one], at = Position[inside /. m_meanOf :> Hold[Evaluate[Hash[m]]], one]},
            If[Length[at] == 1 && separate[one, others] &&
                AllTrue[Table[Extract[inside, Append[Take[First[at], u], 0]], {u, 0, Length[First[at]] - 1}],
                  MemberQ[{Dot, KroneckerProduct, Tr, Transpose, ConjugateTranspose, Conjugate, Times, Plus, Re, Im}, #] &],
              inside = ReplacePart[inside, First[at] -> meanOf[one]]]],
          {one, randomIn[bare]}];
        If[randomIn[inside /. meanOf[_] -> 1] === {}, inside, meanOf[inside]]];
      settled[x_] := spread[FixedPoint[# /. avgOf[y_] /; FreeQ[y, avgOf] :> With[{z = spread[y]}, If[Head[z] === Plus, settle /@ z, settle[z]]] &, spread[x], 12]];
      (* What the assumptions give for a mean. *)
      meanRules[] := DeleteCases[Flatten[Cases[avgParts, HoldPattern[Equal[a_, b_]] /; ! FreeQ[{a, b}, avgOf] :> With[{u = settled[a], w = settled[b]},
        Which[Head[u] === meanOf && FreeQ[w, u], u -> w, Head[w] === meanOf && FreeQ[u, w], w -> u, True, Nothing]], {0, Infinity}]], Null];
      avgProof[groups_] := Block[{apartBy = groups}, Quiet@within[Module[{known = meanRules[], l, u, gap, atoms, stands, names},
        {l, u} = FixedPoint[spread[# /. known] &, settled[#], 8] & /@ {full[[1]], full[[2]]};
        gap = Expand[l - u];
        Which[l === u || gap === 0, True,
          scalarLike[gap],
            atoms = DeleteDuplicates@Cases[{gap}, _meanOf | _Tr | _Det, {0, Infinity}];
            atoms = Select[atoms, Function[a, ! AnyTrue[DeleteCases[atoms, a], ! FreeQ[#, a] &]]];
            stands = Table[Module[{atom}, atom], {Length[atoms]}];
            TrueQ[Simplify[(gap /. Thread[atoms -> stands]) == 0, scalarAssum]],
          True,
            names = Cases[gap, meanOf[x_ /; MemberQ[matSyms, x]] :> x, {0, Infinity}] // DeleteDuplicates;
            stands = Table[Module[{mean}, mean], {Length[names]}];
            gap = gap /. Thread[(meanOf /@ names) -> stands];
            FreeQ[gap, meanOf] && With[{all = Join[Thread[matSyms -> matSyms], Thread[stands -> names]]},
              With[{given = And @@ (Element[First[#], Matrices[findRoot /@ matDims[Last[#]], Complexes]] & /@ all)},
                MatchQ[TensorReduce[gap, Assumptions -> given], 0 | _ConstantArray?(First[#] === 0 &)]]]]], 6, False]]];

    If[isEquation && tolerance === None && ! hasAvg,
      lhsRaw = full[[1]]; rhsRaw = full[[2]];
      lhsNorm = symNorm[lhsRaw];
      rhsNorm = symNorm[rhsRaw];
      If[lhsNorm === rhsNorm, Return[proved[], Module]];
      trDiff = Quiet@within[
        With[{tAssum = And @@ Join[
          Table[With[{r = findRoot[matDims[s][[1]]], c = findRoot[matDims[s][[2]]],
                      dom = If[matField[s] === "real", Reals, Complexes]},
            Element[s, Matrices[{r, c}, dom]]], {s, matSyms}],
          scalarAssumParts]},
          TensorReduce[lhsNorm - rhsNorm, Assumptions -> tAssum]],
        3, $Aborted];
      If[trDiff === 0 || MatchQ[trDiff, _ConstantArray] && First[trDiff] === 0,
        Return[proved[], Module]]];

    (* === Randomized Concrete Matrix Sampling === *)
    allDimKeys = DeleteDuplicates[findRoot /@ Flatten[Values[matDims]]];
    allDimKeys = Select[allDimKeys, ! IntegerQ[#] &];
    hasRect = Length[allDimKeys] > 1;
    (* Sizes made from others, such as d^2 beside d, or 2^n: the letters in them are drawn and the sizes worked out from those. *)
    dimClasses = GroupBy[DeleteDuplicates@Join[Keys[dsuParent], Values[dsuParent], Flatten[Values[matDims]]], findRoot];
    linkedSizes = AnyTrue[Flatten[Values[dimClasses]], ! IntegerQ[#] && ! isName[#] &];
    If[linkedSizes, hasRect = AnyTrue[matSyms, findRoot[matDims[#][[1]]] =!= findRoot[matDims[#][[2]]] &];
      dimBase = varsOf[Flatten[Values[dimClasses]]]];
    dimTable := dimTable = Module[{worth, free, tries, fits},
      (* A letter that stands for a size worked out from others isn't drawn itself. *)
      worth = Flatten[KeyValueMap[Function[{root, members}, With[{made = SelectFirst[members, ! isName[#] &, None]},
        If[made === None, With[{names = Select[members, isName]}, If[Length[names] > 1, (# -> First[names]) & /@ Rest[names], {}]],
          (# -> made) & /@ Select[members, isName[#] && FreeQ[made, #] &]]]], dimClasses]];
      free = Complement[dimBase, worth[[All, 1]]];
      If[Length[free] > 6, Return[{}, Module]];
      tries = Tuples[If[! FreeQ[Cases[Keys[dimClasses] ~Join~ Flatten[Values[dimClasses]], Power[_, x_] :> x, {0, Infinity}], #], {1, 2, 3}, {2, 3, 4}] & /@ free];
      fits = DeleteCases[Table[Module[{at = Thread[free -> t], sizes, all},
          sizes = Map[(Nest[# /. worth &, #, 4] /. at) &, dimClasses, {2}];
          all = DeleteDuplicates /@ sizes;
          If[AllTrue[Values[all], MatchQ[#, {_Integer?Positive}] &] && Max[Flatten[Values[all]]] <= 81 &&
              FreeQ[Quiet[scalarAssumParts /. Join[at, Thread[dimBase -> (Nest[# /. worth &, #, 4] /. at & /@ dimBase)]]], False, {1}],
            Join[First /@ all, AssociationThread[dimBase -> (Nest[# /. worth &, #, 4] /. at & /@ dimBase)]], None]], {t, tries}], None];
      fits = SortBy[fits, {Length[free] - Length[DeleteDuplicates[free /. Normal[#]]] &, Max[Values[#]] &, Total[Values[#]] &}];
      (* Two sizes can agree by accident, as 2^n and 2 n do for n = 1 and 2, so there are three wherever three can be had. *)
      With[{small = Select[fits, Max[Values[#]] <= 27 &]}, Take[If[Length[small] >= 3, small, fits], UpTo[Min[4, Max[3, Length[small]]]]]]];
    scalarVars = Complement[varsOf[{full, scalarAssumParts, If[hasAvg, Select[avgParts, ! FreeQ[#, avgOf] &], {}], moreAssum}], Join[matSyms, vecSyms, dimSyms, dimBase]];
    drawScalar[v_] := With[{
      isInt = TrueQ[Quiet@Simplify[Element[v, Integers], scalarAssum]],
      isReal = TrueQ[Quiet@Simplify[Element[v, Reals], scalarAssum]],
      isNeg = Quiet@Simplify[v > 0, scalarAssum] === False,
      isPos = Quiet@Simplify[v < 0, scalarAssum] === False},
      Which[
        isInt, RandomInteger[{1, 5}],
        isNeg, -RandomReal[{0.4, 2.5}],
        isPos, RandomReal[{0.4, 2.5}],
        isReal || allReal, RandomReal[{0.4, 2.5}] * RandomChoice[{-1, 1}],
        True, RandomReal[{0.4, 2.5}] * Exp[I RandomReal[{-Pi, Pi}]]]];

    chooseSizes[] := Module[{pool, valid},
      If[allDimKeys === {},
        Return[ConstantArray[<||>, 7], Module]];
      If[linkedSizes, Return[Join[dimTable, dimTable], Module]];
      If[! hasRect,
        With[{d = First[allDimKeys]},
          valid = Select[{2, 3, 4, 5}, Function[n, Quiet[And @@ (dimAssumParts /. d -> n)] =!= False]];
          If[valid === {}, valid = {2, 3, 4}];
          Return[Flatten[Table[d -> n, {n, Take[valid, UpTo[3]]}, {k, If[n == 3, 3, 2]}]] /. (a_ -> b_) :> <|a -> b|>, Module]]];
      pool = {{2, 3, 4}, {3, 2, 4}, {4, 2, 3}, {2, 4, 3}, {3, 4, 2}, {4, 3, 2}};
      Table[
        With[{vals = pool[[Mod[i - 1, Length[pool]] + 1]]},
          AssociationThread[allDimKeys -> Table[vals[[Mod[j - 1, Length[vals]] + 1]], {j, Length[allDimKeys]}]]],
        {i, 7}]];

    drawRaw[r_, c_, fld_, intMode_: False] := Which[
      intMode && fld === "real", RandomInteger[{-3, 3}, {r, c}],
      intMode, RandomInteger[{-2, 2}, {r, c}] + I RandomInteger[{-2, 2}, {r, c}],
      fld === "real", RandomReal[{-1.5, 1.5}, {r, c}],
      True, RandomReal[{-1.5, 1.5}, {r, c}] + I RandomReal[{-1.5, 1.5}, {r, c}]];

    drawMatrix[r_, c_, fldIn_, props_List, trialIdx_, intMode_: False] := Module[{fld = If[fldIn === "real", "real", "complex"], m, g, h, u, d, attempts = 0},
      If[r =!= c,
        Return[drawRaw[r, c, fld, intMode], Module]];
      Which[
        MemberQ[props, "pd"],
          g = drawRaw[r, r, fld, False];
          If[fld === "real", 0.5 (g + Transpose[g]); Transpose[g] . g + 0.5 IdentityMatrix[r],
            ConjugateTranspose[g] . g + 0.5 IdentityMatrix[r]],
        MemberQ[props, "psd"],
          If[EvenQ[trialIdx] && r >= 2,
            g = drawRaw[r - 1, r, fld, False];
            If[fld === "real", Transpose[g] . g, ConjugateTranspose[g] . g],
            g = drawRaw[r, r, fld, False];
            If[fld === "real", Transpose[g] . g + 0.3 IdentityMatrix[r], ConjugateTranspose[g] . g + 0.3 IdentityMatrix[r]]],
        MemberQ[props, "unitary"],
          g = drawRaw[r, r, "complex", False];
          h = 0.5 (g + ConjugateTranspose[g]);
          Quiet@MatrixExp[I * h],
        MemberQ[props, "orthogonal"],
          g = drawRaw[r, r, "real", False];
          h = 0.5 (g - Transpose[g]);
          u = Quiet@MatrixExp[h];
          If[OddQ[trialIdx], u = ReplacePart[u, 1 -> -u[[1]]]];
          u,
        MemberQ[props, "hermitian"],
          g = drawRaw[r, r, fld, intMode];
          If[fld === "real", (g + Transpose[g]) / 2, (g + ConjugateTranspose[g]) / 2],
        MemberQ[props, "antihermitian"],
          g = drawRaw[r, r, fld, intMode];
          If[fld === "real", (g - Transpose[g]) / 2, (g - ConjugateTranspose[g]) / 2],
        MemberQ[props, "symmetric"],
          g = drawRaw[r, r, fld, intMode];
          (g + Transpose[g]) / 2,
        MemberQ[props, "antisymmetric"],
          g = drawRaw[r, r, fld, intMode];
          (g - Transpose[g]) / 2,
        MemberQ[props, "diagonal"],
          DiagonalMatrix[If[fld === "real", RandomReal[{-2, 2}, r], RandomReal[{-2, 2}, r] + I RandomReal[{-2, 2}, r]]],
        MemberQ[props, "normal"],
          g = drawRaw[r, r, fld, False];
          h = If[fld === "real", 0.5 (g - Transpose[g]), I * 0.5 (g + ConjugateTranspose[g])];
          u = Quiet@MatrixExp[h];
          d = DiagonalMatrix[If[fld === "real", RandomReal[{-2, 2}, r], RandomReal[{-2, 2}, r] + I RandomReal[{-2, 2}, r]]];
          u . d . ConjugateTranspose[u],
        MemberQ[props, "projector"],
          g = drawRaw[r, r, fld, False];
          h = If[fld === "real", 0.5 (g - Transpose[g]), I * 0.5 (g + ConjugateTranspose[g])];
          u = Quiet@MatrixExp[h];
          d = DiagonalMatrix[Table[RandomChoice[{0, 1}], {r}]];
          u . d . ConjugateTranspose[u],
        MemberQ[props, "involution"],
          g = drawRaw[r, r, fld, False];
          h = If[fld === "real", 0.5 (g - Transpose[g]), I * 0.5 (g + ConjugateTranspose[g])];
          u = Quiet@MatrixExp[h];
          d = DiagonalMatrix[Table[RandomChoice[{-1, 1}], {r}]];
          u . d . ConjugateTranspose[u],
        MemberQ[props, "invertible"] || ! FreeQ[full, Inverse | MatrixLog],
          While[attempts < 12,
            attempts++;
            m = drawRaw[r, r, fld, intMode];
            If[NumericQ[Quiet@Det[m]] && Abs[N[Quiet@Det[m]]] > 10^-3, Return[m, Module]]];
          drawRaw[r, r, fld, False] + 2.0 IdentityMatrix[r],
        True,
          While[attempts < 6,
            attempts++;
            m = drawRaw[r, r, fld, intMode];
            If[! intMode || (NumericQ[Quiet@Det[m]] && Abs[Det[m]] > 0), Return[m, Module]]];
          m]];

    (* The values of one trial. With an average, what is random gets a handful of outcomes with random weights: independent groups are
       drawn from lists of their own and everything else from the same one, so that nothing is independent that isn't said to be. *)
    drawTrialValues[dMap_Association, trialIdx_, options___] := Module[{base = drawFixed[dMap, trialIdx, options], moving, model, outcomes, kinds, weights, drawn, values, vals, tries, one},
      If[! hasAvg || random === {}, Return[base, Module]];
      model = avgModel[];
      If[model === None, Return[$Failed, Module]];
      moving = Select[random, MemberQ[base[[All, 1]], #] &];
      kinds = Last[model];
      outcomes = Tuples[Range[kinds], model[[2]]];
      one[] := (tries = 0; While[tries < 12, tries++; drawn = Select[drawFixed[dMap, trialIdx, options], MemberQ[moving, First[#]] &];
        If[Quiet[scalarAssum /. Join[drawn, base]] =!= False, Break[]]]; drawn);
      weights = Table[Normalize[RandomReal[{0.3, 1.}, kinds], Total], {model[[2]]}];
      weights = Table[Times @@ MapThread[Part, {weights, outcome}], {outcome, outcomes}];
      values = <||>;
      Do[With[{lists = Table[one[], {kinds}]},
          Do[If[First[model][x] === at, values[x] = Table[x /. lists[[outcome[[at]]]], {outcome, outcomes}]], {x, moving}]], {at, model[[2]]}];
      With[{lists = Table[one[], {Length[outcomes]}]}, Do[If[First[model][x] === 0, values[x] = (x /. #) & /@ lists], {x, moving}]];
      vals = Join[Table[x -> First[values[x]], {x, moving}], {spaceOf -> {weights, Table[Table[x -> values[x][[w]], {x, moving}], {w, Length[outcomes]}]}},
        Select[base, ! MemberQ[moving, First[#]] &]];
      pinned = {};
      Do[vals = adjust[vals, part], {2}, {part, Cases[avgParts, HoldPattern[Equal[_, _]], {0, Infinity}]}];
      vals];
    (* Which list each random quantity is drawn from (0: one that all the others may bear on), how many lists, and outcomes in each.
       "whole" is False where the entries say more than such lists can show, so that agreement proves too little. *)
    avgModel[] := Module[{used, entries, covers, main, others, place, count, colour = <||>, x},
      used = DeleteDuplicates@Join[randomIn[List @@ full], randomIn[Select[avgParts, ! FreeQ[#, avgOf] &]]];
      entries = DeleteCases[Map[Intersection[#, used] &, #], {}] & /@ apartBy;
      entries = DeleteDuplicates@Select[entries, Length[#] > 1 &];
      (* Whether one entry already says all that another does: whoever the other sets apart, it sets apart too. *)
      covers[one_, other_] := SubsetQ[Flatten[one], Flatten[other]] && AllTrue[one, Function[group, Count[other, g_ /; IntersectingQ[g, group]] <= 1]];
      main = Which[entries === {}, {}, True, SelectFirst[entries, Function[one, AllTrue[entries, covers[one, #] &]], None]];
      place = If[main =!= None,
        Join @@ MapIndexed[Function[{group, at}, (# -> First[at]) & /@ group], main],
        Do[
          others = Flatten[Function[entry, If[FreeQ[entry, x], {}, Select[entry, ! MemberQ[#, x] &]]] /@ entries];
          colour[x] = First[Complement[Range[Length[used] + 1], DeleteMissing[Lookup[colour, others]]]],
          {x, Intersection[used, Flatten[entries]]}];
        Normal[colour]];
      count = Max[1, Last /@ place];
      (* Where nothing is said to be independent, everything comes from one list; else what no entry names may depend on all. *)
      place = Association[(# -> If[entries === {}, 1, 0]) & /@ random, place];
      If[count > 5, None, {place, count, main =!= None, Which[count == 1, 4, count <= 3, 3, True, 2]}]];
    (* A random quantity moved, or stretched, so that its mean is what an assumption says. *)
    adjust[vals_, HoldPattern[Equal[a_, b_]]] := Module[{x, goal, square, space = Replace[spaceOf, vals], old, mean, new, power, spreadOut, wanted, tidyUp},
      If[Head[a] =!= avgOf && Head[b] === avgOf, Return[adjust[vals, b == a], Module]];
      If[Head[a] =!= avgOf, Return[vals, Module]];
      {x, power} = Replace[First[a], {Power[y_, 2] :> {y, 2}, y_ :> {y, 1}}];
      (* A plain name for the mean, as in E[x] == m, takes the mean of what was drawn. Whatever else has that mean is moved to it. *)
      If[power == 1 && MemberQ[random, x] && ListQ[space] && isName[b] && ! MemberQ[random, b] && ! MemberQ[pinned, b] && ! MemberQ[dimBase, b],
        AppendTo[pinned, b];
        Return[Join[{b -> First[space] . ((x /. #) & /@ Last[space])}, DeleteCases[vals, b -> _]], Module]];
      goal = Quiet@evalMat[b, vals];
      If[! MemberQ[random, x] || ! ListQ[space] || goal === $Failed, Return[vals, Module]];
      old = (x /. #) & /@ Last[space]; mean = First[space] . old;
      new = Which[
        MatrixQ[mean],
          goal = If[NumericQ[goal] && goal == 0, 0. mean, goal];
          If[power != 1 || Dimensions[goal] =!= Dimensions[mean], Return[vals, Module]];
          If[flat, goal & /@ old, If[IntersectingQ[Lookup[matProps, x, {}], {"pd", "psd"}],
            With[{m = Quiet@Check[MatrixPower[goal, 1/2] . Inverse[MatrixPower[mean, 1/2]], $Failed]}, If[MatrixQ[m, NumericQ], (m . # . ConjugateTranspose[m]) & /@ old, old]],
            (# - mean + goal) & /@ old]],
        ! NumericQ[goal] || ! NumericQ[mean], old,
        power == 1, With[{moved = old - mean + goal}, If[AllTrue[moved, Quiet[scalarAssum /. x -> #] =!= False &] || mean == 0, moved, old goal/mean]],
        True,
          wanted = goal - mean^2; spreadOut = First[space] . (old - mean)^2;
          If[Abs[spreadOut] < 10^-9, old, mean + (old - mean) Sqrt[wanted/spreadOut]]];
      Join[{x -> First[new], spaceOf -> {First[space], MapThread[Append[DeleteCases[#1, x -> _], x -> #2] &, {Last[space], new}]}},
        DeleteCases[vals, (x -> _) | (spaceOf -> _)]]];

    drawFixed[dMap_Association, trialIdx_, fieldOverride_: None, extraProp_: None, forceCommute_: False, intMode_: False] := Module[
      {mRules = {}, sRules = {}, dRules = Normal[dMap], dimOf, cliqueMap = <||>, cliqueU = <||>, buildCliques},
      dimOf[expr_] := Replace[findRoot[expr], dMap];
      dRules = DeleteDuplicatesBy[Join[Normal[dMap], (# -> dimOf[#]) & /@ dimSyms], First];
      sRules = (# -> If[intMode, RandomInteger[{1, 4}], drawScalar[#]]) & /@ scalarVars;
      (* Build commuting cliques per compatible square dimension so X.Y == Y.X works alongside rectangular matrices. *)
      buildCliques[] := Module[{edges, cid = 0, sqAll, bfs, visited = {}, queue, cur, nbrs, comp, dimN, fldC, gc, seed, m, s1},
        edges = If[forceCommute,
          With[{sq = Select[matSyms, dimOf[matDims[#][[1]]] === dimOf[matDims[#][[2]]] &]},
            Flatten[Table[With[{dimI = dimOf[matDims[s1][[1]]]},
              Select[sq, # =!= s1 && dimOf[matDims[#][[1]]] === dimI &] /. s2_ :> {s1, s2}], {s1, sq}], 1]],
          commPairs];
        sqAll = DeleteDuplicates@Flatten[edges];
        Do[
          If[! MemberQ[visited, seed],
            comp = {}; queue = {seed};
            While[queue =!= {},
              cur = First[queue]; queue = Rest[queue];
              If[! MemberQ[visited, cur],
                AppendTo[visited, cur]; AppendTo[comp, cur];
                nbrs = DeleteDuplicates@Flatten@Select[edges, MemberQ[#, cur] &];
                queue = Join[queue, Complement[nbrs, visited]]]];
            If[Length[comp] >= 2,
              dimN = dimOf[matDims[First[comp]][[1]]];
              If[AllTrue[comp, dimOf[matDims[#][[1]]] === dimN && dimOf[matDims[#][[2]]] === dimN &],
                cid++;
                fldC = If[fieldOverride === "real", "real", "complex"];
                gc = drawRaw[dimN, dimN, fldC, False];
                cliqueU[cid] = Quiet@MatrixExp[If[fldC === "real", 0.5 (gc - Transpose[gc]), I * 0.5 (gc + ConjugateTranspose[gc])]];
                Do[cliqueMap[m] = cid, {m, comp}]]]],
          {seed, sqAll}]];
      If[forceCommute || commPairs =!= {}, buildCliques[]];
      Do[
        With[{r = dimOf[matDims[s][[1]]], c = dimOf[matDims[s][[2]]],
              fld = If[fieldOverride =!= None, fieldOverride, matField[s]],
              ps = DeleteDuplicates@Join[Lookup[matProps, s, {}], If[extraProp =!= None, {extraProp}, {}]]},
          If[KeyExistsQ[cliqueMap, s],
            With[{uMat = cliqueU[cliqueMap[s]],
                  spec = Table[If[fld === "real" || MemberQ[ps, "hermitian"] || MemberQ[ps, "symmetric"] || MemberQ[ps, "pd"] || MemberQ[ps, "psd"],
                    If[MemberQ[ps, "pd"], RandomReal[{0.5, 2.5}], RandomReal[{-2, 2}]],
                    RandomReal[{-2, 2}] + I RandomReal[{-2, 2}]], {r}]},
              AppendTo[mRules, s -> (uMat . DiagonalMatrix[spec] . ConjugateTranspose[uMat])]],
            AppendTo[mRules, s -> drawMatrix[r, c, fld, ps, trialIdx, intMode]]]],
        {s, matSyms}];
      Do[
        With[{r = dimOf[matDims[v][[1]]],
              fld = If[fieldOverride =!= None, fieldOverride, matField[v]]},
          AppendTo[mRules, v -> If[fld === "real", RandomReal[{-1.5, 1.5}, {r, 1}], RandomReal[{-1.5, 1.5}, {r, 1}] + I RandomReal[{-1.5, 1.5}, {r, 1}]]]],
        {v, vecSyms}];
      (* A stated trace, or a vector stated to have length 1. *)
      Do[Replace[part, {
          (HoldPattern[Equal[Tr[x_], c_]] | HoldPattern[Equal[c_, Tr[x_]]]) /; MemberQ[matSyms, x] && NumericQ[c /. sRules] :>
            With[{m = x /. mRules, want = N[c /. sRules], ps = Lookup[matProps, x, {}]},
              If[MatrixQ[m, NumericQ] && Length[m] == Length[First[m]] && ! IntersectingQ[ps, {"unitary", "orthogonal", "projector", "involution"}],
                mRules = mRules /. (x -> _) :> (x -> If[IntersectingQ[ps, {"pd", "psd"}] && Abs[Tr[m]] > 0, m want/Tr[m], m + (want - Tr[m]) IdentityMatrix[Length[m]]/Length[m]])]],
          HoldPattern[Equal[Dot[(Transpose | ConjugateTranspose)[x_], x_], 1]] /; MemberQ[vecSyms, x] :>
            With[{m = N[x /. mRules]}, mRules = mRules /. (x -> _) :> (x -> m/Norm[Flatten[m]])],
          _ :> Null}], {part, matAssumParts}];
      Join[mRules, dRules, sRules]];

    squeeze1[{{x_}}] := x;
    squeeze1[e_] := e;

    matPropNumericQ[prop_, m_] := If[! MatrixQ[m, NumericQ] || Length[m] =!= Length[First[m]], False,
      Module[{nm = N[m], n = Length[m], id, tol = 10^-7, scale},
        id = IdentityMatrix[n];
        scale = Max[1., Max[Abs[Flatten[nm]]]];
        Switch[prop,
          "hermitian", Max[Abs[Flatten[nm - ConjugateTranspose[nm]]]] <= tol * scale,
          "antihermitian", Max[Abs[Flatten[nm + ConjugateTranspose[nm]]]] <= tol * scale,
          "symmetric", Max[Abs[Flatten[nm - Transpose[nm]]]] <= tol * scale,
          "antisymmetric", Max[Abs[Flatten[nm + Transpose[nm]]]] <= tol * scale,
          "unitary", Max[Abs[Flatten[ConjugateTranspose[nm] . nm - id]]] <= tol * scale,
          "orthogonal", Max[Abs[Flatten[Im[nm]]]] <= tol * scale && Max[Abs[Flatten[Transpose[nm] . nm - id]]] <= tol * scale,
          "pd", Max[Abs[Flatten[nm - ConjugateTranspose[nm]]]] <= tol * scale && Min[Re[Quiet@Eigenvalues[nm]]] > 10^-9,
          "psd", Max[Abs[Flatten[nm - ConjugateTranspose[nm]]]] <= tol * scale && Min[Re[Quiet@Eigenvalues[nm]]] > -10^-7 * scale,
          "diagonal", Max[Abs[Flatten[nm - DiagonalMatrix[Diagonal[nm]]]]] <= tol * scale,
          "normal", Max[Abs[Flatten[nm . ConjugateTranspose[nm] - ConjugateTranspose[nm] . nm]]] <= tol * scale * scale,
          "invertible", Abs[Quiet@Det[nm]] > 10^-10,
          _, False]]];

    evalMat[expr_, vals_] := Module[{rec},
      rec[e_] := Which[
        NumericQ[e], N[e],
        isName[e], Replace[e, vals],
        Head[e] === avgOf, With[{space = Replace[spaceOf, vals]},
          If[! ListQ[space], $Failed, With[{each = evalMat[First[e], Join[#, vals]] & /@ Last[space]}, If[MemberQ[each, $Failed], $Failed, First[space] . each]]]],
        Head[e] === quodMatProp, matPropNumericQ[First[e], rec[e[[2]]]],
        Head[e] === IdentityMatrix && Length[e] == 1, IdentityMatrix[Round[Re[rec[First[e]]]]],
        Head[e] === Transpose && Length[e] == 1, Transpose[rec[First[e]]],
        Head[e] === ConjugateTranspose && Length[e] == 1, ConjugateTranspose[rec[First[e]]],
        Head[e] === Inverse && Length[e] == 1,
          With[{m = rec[First[e]]}, If[MatrixQ[m, NumericQ], Quiet@Check[Inverse[m], $Failed], $Failed]],
        Head[e] === PseudoInverse && Length[e] == 1,
          With[{m = rec[First[e]]}, If[MatrixQ[m, NumericQ], Quiet@Check[PseudoInverse[m], $Failed], $Failed]],
        Head[e] === MatrixExp && Length[e] == 1,
          With[{m = rec[First[e]]}, If[MatrixQ[m, NumericQ], Quiet@Check[MatrixExp[m], $Failed], $Failed]],
        Head[e] === MatrixLog && Length[e] == 1,
          With[{m = rec[First[e]]}, If[MatrixQ[m, NumericQ], Quiet@Check[MatrixLog[m], $Failed], $Failed]],
        Head[e] === MatrixPower && Length[e] == 2,
          With[{m = rec[e[[1]]], k = rec[e[[2]]]}, If[MatrixQ[m, NumericQ] && NumericQ[k], Quiet@Check[MatrixPower[m, Round[Re[k]]], $Failed], $Failed]],
        Head[e] === Tr && Length[e] == 1,
          With[{m = rec[First[e]]}, If[MatrixQ[m, NumericQ], Tr[m], $Failed]],
        Head[e] === Det && Length[e] == 1,
          With[{m = rec[First[e]]}, If[MatrixQ[m, NumericQ], Det[m], $Failed]],
        Head[e] === KroneckerProduct,
          With[{items = rec /@ List @@ e}, If[AllTrue[items, MatrixQ[#, NumericQ] &], KroneckerProduct @@ items, $Failed]],
        Head[e] === Dot,
          Module[{acc = rec[First[e]], nxt},
            Do[
              nxt = rec[arg];
              If[acc === $Failed || nxt === $Failed, Return[$Failed, Module]];
              acc = If[MatrixQ[acc] && MatrixQ[nxt], acc . nxt, squeeze1[acc] * squeeze1[nxt]],
              {arg, Rest[List @@ e]}];
            acc],
        Head[e] === Plus,
          Module[{items = rec /@ List @@ e},
            If[MemberQ[items, $Failed], $Failed,
              If[AnyTrue[items, MatrixQ] && AnyTrue[items, NumericQ],
                Total[squeeze1 /@ items],
                Total[items]]]],
        Head[e] === Times,
          Module[{items = rec /@ List @@ e},
            If[MemberQ[items, $Failed], $Failed,
              Times @@ (squeeze1 /@ items)]],
        Head[e] === Power && Length[e] == 2,
          With[{b = squeeze1[rec[e[[1]]]], p = squeeze1[rec[e[[2]]]]},
            If[b === $Failed || p === $Failed, $Failed, Quiet@Check[b^p, $Failed]]],
        MemberQ[{Greater, GreaterEqual, Less, LessEqual, Equal, Unequal}, Head[e]] && Length[e] == 2,
          With[{l = squeeze1[rec[e[[1]]]], r = squeeze1[rec[e[[2]]]]},
            If[l === $Failed || r === $Failed, $Failed,
              If[NumericQ[l] && NumericQ[r],
                Switch[Head[e],
                  Greater, Re[l] > Re[r] + 10^-9 Max[1., Abs[Re[r]]] && Abs[Im[l]] < 10^-7,
                  GreaterEqual, Re[l] >= Re[r] - 10^-9 Max[1., Abs[Re[r]]] && Abs[Im[l]] < 10^-7,
                  Less, Re[l] < Re[r] - 10^-9 Max[1., Abs[Re[r]]] && Abs[Im[l]] < 10^-7,
                  LessEqual, Re[l] <= Re[r] + 10^-9 Max[1., Abs[Re[r]]] && Abs[Im[l]] < 10^-7,
                  Equal, Abs[l - r] <= 10^-7 Max[1., Abs[l], Abs[r]],
                  Unequal, Abs[l - r] > 10^-7 Max[1., Abs[l], Abs[r]],
                  _, False],
                Head[e][l, r]]]],
        ! FreeQ[e, avgOf] && MemberQ[{Abs, Arg, Re, Im, Conjugate, Sign, Log, Exp, Sin, Cos, Tan, Sinh, Cosh, Tanh, ArcTan, ArcSin, ArcCos, Erf, Erfc, Gamma, Max, Min}, Head[e]],
          With[{items = squeeze1 /@ rec /@ List @@ e}, If[MemberQ[items, $Failed], $Failed, Quiet@Check[N[Head[e] @@ items], $Failed]]],
        True, Quiet@Check[N[e /. vals], $Failed]];
      rec[expr]];

    compareMat[lv_, rv_] := Module[{a = squeeze1[lv], b = squeeze1[rv], err, size, tol = If[tolerance === None, 10^-7, tolerance]},
      If[a === $Failed || b === $Failed, Return[None, Module]];
      If[MatrixQ[a] && MatrixQ[b] && Dimensions[a] =!= Dimensions[b], Return[{"shapes", a, b}, Module]];
      If[! AllTrue[Flatten[{a, b}], NumericQ], Return[None, Module]];
      err = Max[Abs[Flatten[{a - b}]]];
      size = Max[1., Max[Abs[Flatten[{a}]]], Max[Abs[Flatten[{b}]]]];
      If[! NumericQ[err], Return[None, Module]];
      {TrueQ[err <= tol * size], a, b}];

    (* Whether everything assumed holds at the values drawn. Only then does a difference say anything against the step. *)
    sameValue[a_, b_] := Which[a === $Failed || b === $Failed, True,
      TrueQ[Dimensions[a] === Dimensions[b]] || NumericQ[a] && a == 0 || NumericQ[b] && b == 0,
        With[{gap = Flatten[{a - b}], size = Max[1., Abs[Flatten[{a}]], Abs[Flatten[{b}]]]}, ! AllTrue[gap, NumericQ] || Max[Abs[gap]] <= 10^-6 size],
      True, False];
    holdsAt[part_, vals_] := Which[
      Head[part] === And, AllTrue[List @@ part, holdsAt[#, vals] &],
      MatchQ[part, HoldPattern[Element[_, _Matrices | _Vectors]]], True,
      Head[part] === Equal && Length[part] == 2, sameValue[squeeze1[Quiet@evalMat[part[[1]], vals]], squeeze1[Quiet@evalMat[part[[2]], vals]]],
      True, Quiet@evalMat[part, vals] =!= False];
    satisfied[vals_] := Module[{outcomes = Replace[spaceOf, vals]},
      outcomes = If[ListQ[outcomes], Join[#, vals] & /@ Last[outcomes], {vals}];
      AllTrue[outcomes, Function[at, Quiet[scalarAssum /. at] =!= False && AllTrue[Join[matAssumParts, moreAssum], holdsAt[#, at] &]]] &&
        (! hasAvg || AllTrue[Select[avgParts, ! FreeQ[#, avgOf] &], holdsAt[#, vals] &])];

    runTrials[fieldOverride_: None, extraProp_: None, forceCommute_: False, maxTrials_: 7, intMode_: False] := Module[
      {sizesList = chooseSizes[], ok = 0, bad = None, vals, lv, rv, cmp, cv, diagSizes = {}},
      If[sizesList === {}, Return[{0, None, {}}, Module]];
      Do[
        If[i > maxTrials, Break[]];
        vals = drawTrialValues[sizesList[[Mod[i - 1, Length[sizesList]] + 1]], i, fieldOverride, extraProp, forceCommute, intMode];
        (* Values that an assumption such as 0 < p < 1 rules out are drawn again. *)
        Do[If[vals =!= $Failed && Quiet[scalarAssum /. vals] =!= False, Break[]];
          vals = drawTrialValues[sizesList[[Mod[i - 1, Length[sizesList]] + 1]], i, fieldOverride, extraProp, forceCommute, intMode], {10}];
        If[vals === $Failed || Quiet[scalarAssum /. vals] === False, Continue[]];
        If[isEquation,
          lv = Quiet@evalMat[full[[1]], vals];
          rv = Quiet@evalMat[full[[2]], vals];
          cmp = compareMat[lv, rv];
          Which[
            cmp === None, Null,
            cmp[[1]] === "shapes", Return[{0, {"shapes", vals, lv, rv}, {}}, Module],
            TrueQ[cmp[[1]]], ok++; AppendTo[diagSizes, sizesList[[Mod[i - 1, Length[sizesList]] + 1]]],
            satisfied[vals], bad = {vals, cmp[[2]], cmp[[3]]}; Break[],
            True, Null],
          (* Claim check: *MatrixQ or scalar inequality *)
          cv = Quiet@evalMat[full[[1]], vals];
          Which[
            cv === True, ok++,
            cv === False, If[satisfied[vals], bad = {vals, False, True}; Break[]],
            MatchQ[cv, (_Greater | _GreaterEqual | _Less | _LessEqual | _Equal | _Unequal)],
              With[{l = squeeze1[Quiet@evalMat[cv[[1]], vals]], r = squeeze1[Quiet@evalMat[cv[[2]], vals]]},
                If[NumericQ[l] && NumericQ[r],
                  With[{okI = Switch[Head[cv],
                    Greater, Re[l] > Re[r] - 10^-9 && Abs[Im[l]] < 10^-7,
                    GreaterEqual, Re[l] >= Re[r] - 10^-9 && Abs[Im[l]] < 10^-7,
                    Less, Re[l] < Re[r] + 10^-9 && Abs[Im[l]] < 10^-7,
                    LessEqual, Re[l] <= Re[r] + 10^-9 && Abs[Im[l]] < 10^-7,
                    Equal, Abs[l - r] <= 10^-7 Max[1., Abs[l], Abs[r]],
                    Unequal, Abs[l - r] > 10^-7 Max[1., Abs[l], Abs[r]],
                    _, None]},
                    Which[okI === True, ok++, okI === False && satisfied[vals], bad = {vals, l, r}; Break[], True, Null]]]],
            True, Null]],
        {i, maxTrials}];
      {ok, bad, diagSizes}];

    If[hasAvg && isEquation && tolerance === None && avgProof[apartBy],
      (* Means that nothing drawn can have may contradict each other, and then anything would follow. *)
      possible[] := AnyTrue[chooseSizes[], With[{vals = drawTrialValues[#, 1]}, vals =!= $Failed && satisfied[vals]] &];
      Return[averaged[If[FreeQ[avgParts, avgOf] || possible[] || Block[{flat = True}, possible[]],
        proved[], plainAnswer["UNSURE_ASSUMPTIONS", <||>]]], Module]];

    (* Main matrix trial run *)
    With[{finalOut = Module[{ok, bad, usedSizes, diag = <||>, cond = <||>, isCond = False, fmtVal, fmtSmall, moving},
      {ok, bad, usedSizes} = runTrials[None, None, commPairs =!= {}, 7, False];
      If[bad =!= None && bad[[1]] === "shapes", Return[plainAnswer["SHAPES", <||>], Module]];
      If[bad === None,
        sizesLabel = Which[
          allDimKeys === {}, "",
          linkedSizes && usedSizes =!= {},
            With[{ns = MinMax[Flatten[Function[used, (findRoot /@ Flatten[Lookup[matDims, matSyms]]) /. Normal[used]] /@ usedSizes]]},
              ToString[First[ns]] <> "×" <> ToString[First[ns]] <> "–" <> ToString[Last[ns]] <> "×" <> ToString[Last[ns]]],
          ! hasRect && usedSizes =!= {},
            With[{ns = Sort@DeleteDuplicates@Flatten[Values /@ usedSizes]},
              If[Length[ns] == 1, ToString[ns[[1]]] <> "×" <> ToString[ns[[1]]],
                ToString[First[ns]] <> "×" <> ToString[First[ns]] <> "–" <> ToString[Last[ns]] <> "×" <> ToString[Last[ns]]]],
          True, "mixed rectangular"];
        If[hasAvg, Return[averaged[If[ok > 0 && avgModel[] =!= None && avgModel[][[3]],
          plainAnswer["NUMERIC_OK", <|"points" -> ok, "domainKind" -> "averages", "sizes" -> sizesLabel, "only" -> ""|>], plainAnswer["INCONCLUSIVE", <||>]]], Module]];
        Return[If[ok > 0, plainAnswer["NUMERIC_OK", <|"points" -> ok, "domainKind" -> "matrices", "sizes" -> sizesLabel, "only" -> ""|>],
          plainAnswer["INCONCLUSIVE", <||>]], Module]];

      (* Try finding a clean small integer 2x2 counterexample for readability when polynomial/rational. *)
      If[isEquation && ! hasRect && FreeQ[full, MatrixExp | MatrixLog],
        With[{r2 = runTrials[None, None, commPairs =!= {}, 6, True]},
          If[r2[[2]] =!= None && r2[[2]][[1]] =!= "shapes", bad = r2[[2]]]]];

      fmtVal[v_] := If[MatrixQ[v, NumericQ] && Length[v] > 4, "a " <> ToString[Length[v]] <> "×" <> ToString[Length[First[v]]] <> " matrix", fmtSmall[v]];
      fmtSmall[v_] := If[MatrixQ[v, NumericQ], text[Map[If[Abs[Im[#]] < 10^-9, Round[Re[#], 10^-5], Round[#, 10^-5]] &, v, {2}]],
        If[NumericQ[v], text[If[Abs[Im[v]] < 10^-9, Round[Re[v], 10^-5], Round[v, 10^-5]]], text[v]]];

      (* Matrix-aware ratio diagnosis (e.g. sign flip -1 or constant factor). *)
      If[isEquation && AllTrue[Flatten[{bad[[2]], bad[[3]]}], NumericQ],
        Module[{a = Flatten[{bad[[2]]}], b = Flatten[{bad[[3]]}], nz, r0, candidates, hit, extraOk = 0},
          nz = Select[Transpose[{a, b}], Abs[#[[2]]] > 10^-7 &];
          If[nz =!= {},
            r0 = nz[[1, 1]] / nz[[1, 2]];
            If[Max[Abs[a - r0 * b]] <= 10^-6 Max[1., Max[Abs[a]], Max[Abs[b]]],
              candidates = {-1, 2, -2, 1/2, -1/2, 4, 1/4, Pi, -Pi, 1/Pi, 2 Pi, -2 Pi, I, -I};
              hit = SelectFirst[candidates, Abs[r0 - N[#]] <= 10^-6 Max[1., Abs[N[#]]] &, None];
              If[hit =!= None,
                Do[
                  With[{vals2 = drawTrialValues[First[chooseSizes[]], k + 10, None, None, commPairs =!= {}, False]},
                    With[{l2 = If[vals2 === $Failed, None, Quiet@evalMat[full[[1]], vals2]], r2 = If[vals2 === $Failed, None, Quiet@evalMat[full[[2]], vals2]]},
                      If[AllTrue[Flatten[{l2, r2}], NumericQ] && Dimensions[l2] === Dimensions[r2] &&
                         Max[Abs[Flatten[{l2 - N[hit] * r2}]]] <= 10^-6 Max[1., Max[Abs[Flatten[{l2}]]], Max[Abs[Flatten[{r2}]]]],
                        extraOk++]]],
                  {k, 2}];
                If[extraOk >= 2, diag = <|"relation" -> "ratio", "factor" -> text[hit], "factorTeX" -> tex[hit]|>]]]]]];

      (* With an average, what is missing is most often that the random quantities are independent, or that they are real. *)
      If[hasAvg,
        moving = randomIn[List @@ full];
        within[
          If[Length[moving] > 1 && apartBy =!= {List /@ moving},
            With[{given = Independent @@ moving, groups = {List /@ moving}},
              If[avgProof[groups] || Block[{apartBy = groups}, With[{got = runTrials[None, None, False, 5, False]}, got[[1]] >= 3 && got[[2]] === None]],
                isCond = True;
                cond = <|"condition" -> text[given], "conditionTeX" -> tex[given], "conditionProved" -> avgProof[groups]|>]]];
          If[! isCond && AnyTrue[scalarVars, ! TrueQ[Quiet@Simplify[Element[#, Reals], scalarAssum]] &],
            With[{got = Block[{allReal = True}, runTrials["real", None, False, 5, False]], given = Element[Alternatives @@ Select[scalarVars, ! FreeQ[full, #] &], Reals]},
              If[got[[1]] >= 3 && got[[2]] === None,
                isCond = True;
                cond = <|"condition" -> text[given], "conditionTeX" -> tex[given], "conditionProved" -> False|>]]], 6, Null];
        Return[averaged[plainAnswer[If[isCond, "CONDITIONAL", "COUNTEREXAMPLE"],
          Join[<|"at" -> "", "leftValue" -> fmtVal[bad[[2]]], "rightValue" -> fmtVal[bad[[3]]]|>, diag, cond]]], Module]];

      (* Probe missing assumptions (capped quickly). *)
      within[
        Module[{untyped = Select[Join[matSyms, vecSyms], matField[#] === "untyped" &], sqMats},
          sqMats = Select[matSyms, findRoot[matDims[#][[1]]] === findRoot[matDims[#][[2]]] &];
          (* 1. Real-only check when field was not declared *)
          If[untyped =!= {},
            With[{rReal = runTrials["real", None, commPairs =!= {}, 4, False]},
              If[rReal[[1]] >= 3 && rReal[[2]] === None,
                isCond = True;
                With[{s = First[untyped], d = findRoot /@ matDims[First[untyped]]},
                  cond = <|"condition" -> text[Element[s, Matrices[d, Reals]]],
                           "conditionTeX" -> tex[Element[s, Matrices[d, Reals]]],
                           "conditionProved" -> False|>]]]];
          (* 2. Commutativity check *)
          If[! isCond && Length[sqMats] >= 2 && commPairs === {},
            With[{rComm = runTrials[None, None, True, 4, False]},
              If[rComm[[1]] >= 3 && rComm[[2]] === None,
                With[{p1 = sqMats[[1]], p2 = sqMats[[2]]},
                  cond = <|"condition" -> text[p1 . p2 == p2 . p1],
                           "conditionTeX" -> tex[p1 . p2 == p2 . p1],
                           "conditionProved" -> False|>]]]];
          (* 3. Hermitian check *)
          If[! isCond && cond === <||> && Length[sqMats] >= 1 && ! AnyTrue[sqMats, MemberQ[Lookup[matProps, #, {}], "hermitian" | "symmetric"] &],
            With[{rHerm = runTrials[None, "hermitian", False, 4, False]},
              If[rHerm[[1]] >= 3 && rHerm[[2]] === None,
                With[{p1 = First[sqMats]},
                  cond = <|"condition" -> text[ConjugateTranspose[p1] == p1],
                           "conditionTeX" -> tex[ConjugateTranspose[p1] == p1],
                           "conditionProved" -> False|>]]]];
          (* 4. Unitary check *)
          If[! isCond && cond === <||> && Length[sqMats] >= 1 && ! AnyTrue[sqMats, MemberQ[Lookup[matProps, #, {}], "unitary" | "orthogonal"] &],
            With[{rUni = runTrials[None, "unitary", False, 4, False]},
              If[rUni[[1]] >= 3 && rUni[[2]] === None,
                With[{p1 = First[sqMats]},
                  cond = <|"condition" -> text[ConjugateTranspose[p1] . p1 == IdentityMatrix[findRoot[matDims[p1][[1]]]]],
                           "conditionTeX" -> tex[ConjugateTranspose[p1] . p1 == IdentityMatrix[findRoot[matDims[p1][[1]]]]],
                           "conditionProved" -> False|>]]]]],
        2, Null];

      With[{atStr = StringRiffle[Table[text[k] <> " = " <> fmtVal[k /. bad[[1]]], {k, Take[Join[matSyms, vecSyms], UpTo[3]]}], ", "]},
        plainAnswer[If[isCond, "CONDITIONAL", "COUNTEREXAMPLE"],
          Join[<|"at" -> atStr, "leftValue" -> fmtVal[bad[[2]]], "rightValue" -> fmtVal[bad[[3]]]|>, diag, cond]]]]},
      finalOut]];

  checkOne[held_Hold, tolerance_, equationIn_Hold : Hold[]] := Module[
    {solved = None, worked = None, name, found, solving, goal, told = None, written, verdict, statement = "", decided = "", evalExpr = "", evalOut = "", asked = False, eliminated = {}, plainAnswer, plainly, unheld, evidence, ran, list, working, conditionProof, qualified, listed = {}, lacking = None, holdsIf = None, failsAt, proved, refuted, safely, side, numL, numR, rough, counted, answer, isEquation, full, start = AbsoluteTime[], sides, lhs, rhs, diff, zero, simp, own, vars, implied, reals, ints, negOnly, posOnly,
      signed, open, draw, compare, sample, allowedQ, farValues, exactly, farPoints, point, diagnose, under, bad = None, okPos = 0, okSigned = 0, okReal = 0, okComplex = 0, claim, result},
    isEquation = Length[held] == 2;
    full = substitute[exact[held]];
    plainAnswer[tag_, extra_] := Join[<|"tag" -> tag,
      "statement" -> statement, "decided" -> decided, "asWritten" -> asked,
      "evaluated" -> evalExpr, "evaluatedResult" -> evalOut, "evidence" -> listed,
      "readLeft" -> tex[HoldForm @@ held[[{1}]]], "readRight" -> If[isEquation, tex[HoldForm @@ held[[{2}]]], ""],
      "usedLeft" -> If[ValueQ[lhs], text[lhs], ""], "usedRight" -> If[ValueQ[rhs], text[rhs], ""],
      "givenTeX" -> Table[tex[Extract[equationIn, i, HoldForm]], {i, Length[equationIn]}], "solvedTeX" -> If[solved === None, "", tex[solved]],
      "workedTeX" -> Which[decided === "True", "", worked =!= None, StringRiffle[tex /@ worked, ",\\quad "], ValueQ[lhs] && ValueQ[rhs], With[{a = lhs, b = rhs}, tex[HoldForm[a == b]]], True, ""],
      "seconds" -> Round[AbsoluteTime[] - start, 0.01]|>, extra];
    (* Where a False statement's solution agrees all the same, it fails only at values where the equations don't fix the name:
       those are the ones to say. *)
    failsAt[] := Module[{unknowns, rest, region, condition},
      unknowns = Select[eliminated /. told["plain"], MemberQ[told["vars"], #] &];
      rest = Complement[told["vars"], unknowns];
      region = With[{u = unknowns, r = rest, broken = told["premise"] && ! told["goal"]},
        Quiet@within[If[u === {}, Reduce[broken, r], Reduce[Exists[u, broken], r]], 8, $Aborted]];
      If[region === $Aborted || ! FreeQ[region, Reduce | Exists], Return[<||>, Module]];
      condition = With[{c = ! region}, Quiet@within[Simplify[c, assum], 3, c]] /. told["back"];
      conditionProof[condition];
      With[{form = asWritten[equationIn, If[isEquation, Replace[held, Hold[a_, b_] :> Hold[a == b]], held], Resolve]},
        If[form =!= None,
          With[{search = Last[form] /. HoldPattern[Resolve[ForAll[v_, p_, g_]]] :> FindInstance[p && ! g, v]},
            With[{found = ran[search]},
              If[MatchQ[found, {{__Rule}..}], list["differ", "Values at which the equations hold and the formula does not", search, text[found]]]]]]];
      <|"condition" -> text[condition], "conditionTeX" -> tex[condition]|>];
    (* The calls behind a verdict. Each is listed as it was run, with what it returned. *)
    ran[call_Hold] := Quiet@within[ReleaseHold[call], 8, $Aborted];
    list[kind_, label_, call_Hold, returned_String] := AppendTo[listed, <|"kind" -> kind, "label" -> label, "code" -> worded[call], "returned" -> returned|>];
    (* Where the step as written wasn't True: the sides worked out one by one with the definitions bound, then compared. "extra" is a
       condition added to the assumptions. Nothing is listed unless the last call returns what it should. *)
    working[extra_Hold] := Module[{binding, premise, conditions, calculus, put, steps = {}, step, values, under, solving1, solutions, compare, got},
      binding = Join[defs, Hold @@ eqRules];
      premise = Join[DeleteCases[given, HoldPattern[Equal[s_, _]] /; MemberQ[Hold /@ eqRules[[All, 1]], Hold[s]]], extra];
      conditions = If[Length[premise] > 1, Replace[premise, Hold[p__] :> Hold[And[p]]], premise];
      calculus = ! FreeQ[{binding, held}, Integrate | Sum | Product | Limit | Series];
      put[e_Hold] := bind[binding, If[calculus && Length[premise] > 0, Replace[Join[conditions, e], Hold[p_, x_] :> Hold[Assuming[p, x]]], e]];
      step[label_, e_Hold] := Module[{call = put[e], value},
        If[call === None, Return[$Aborted, Module]];
        value = ran[call];
        If[value =!= $Aborted && worded[call] =!= text[value], AppendTo[steps, {label, call, text[value]}]];
        value];
      under = If[extra === Hold[], assum, With[{a = assum, b = First[extra]}, If[a === True, b, a && b]]];
      If[isEquation,
        values = If[solving,
          solving1 = With[{u = eliminated}, put[Replace[Replace[equationIn, Hold[e__] :> Hold[{e}]], Hold[q_] :> Hold[Solve[q, u]]]]];
          If[solving1 === None, Return[False, Module]];
          solutions = ran[solving1];
          If[! MatchQ[solutions, {{__Rule}..}] || ! TrueQ[Quiet@within[Simplify[(name /. First[solutions]) - solved == 0, assum], 4, False]], Return[False, Module]];
          AppendTo[steps, {"The equations, solved", solving1, text[solutions]}];
          {name /. First[solutions], step["The formula, with the definitions", held[[{2}]]]},
          {step["The left side", held[[{1}]]], step["The right side", held[[{2}]]]}];
        If[! FreeQ[values, $Aborted], Return[False, Module]];
        compare = With[{a = First[values], b = Last[values], c = under},
          Which[ListQ[a], If[c === True, Hold[FullSimplify[a - b]], Hold[FullSimplify[a - b, c]]],
            c === True, Hold[FullSimplify[a - b == 0]], True, Hold[FullSimplify[a - b == 0, c]]]];
        got = ran[compare];
        If[! (TrueQ[got] || ListQ[got] && AllTrue[Flatten[got], # === 0 &]), Return[False, Module]],
        values = step["The claim, worked out", held /. matPredBack];
        If[values === $Aborted, Return[False, Module]];
        compare = With[{a = values, c = under}, If[c === True, Hold[FullSimplify[a]], Hold[FullSimplify[a, c]]]];
        got = ran[compare];
        If[! TrueQ[got], Return[False, Module]]];
      AppendTo[steps, {If[isEquation, "Their difference", "Simplified"], compare, text[got]}];
      Scan[list["step", #[[1]], #[[2]], #[[3]]] &, steps];
      True];
    (* The proof once the missing condition is added. *)
    conditionProof[condition_] := Module[{extra, goal, form},
      extra = With[{c = condition}, Hold[c]];
      goal = If[isEquation, Replace[held, Hold[a_, b_] :> Hold[a == b]], held];
      form = If[solving, asWritten[Join[equationIn, extra], goal, Resolve], asWritten[extra, goal, FullSimplify]];
      If[form =!= None && TrueQ[ran[Last[form]]],
        list["proof", "With that condition added", Last[form], "True"],
        working[extra]]];
    plainly[goals_Hold] := Module[{form = asWritten[Hold[], goals, FullSimplify]},
      If[form === None || ! TrueQ[Quiet@within[ReleaseHold[Last[form]], 6, None]], Return[False, Module]];
      statement = First[form]; decided = "True"; asked = True];
    unheld[s_String] := StringReplace[s, StartOfString ~~ "HoldForm[" ~~ inside___ ~~ "]" ~~ EndOfString :> inside];
    answer[tag_, extra_: <||>] := If[decided === "False" && MemberQ[{"VERIFIED", "NUMERIC_OK"}, tag],
      plainAnswer["FAILS_AT", failsAt[]], plainAnswer[tag, extra]];
    (* A proof from assumptions that may clash is worth nothing, unless it works from the trusted ones. The sides are worked out anew
       for that, since an integral may already have used the others. *)
    safely[] := With[{given = And @@ trusted}, Quiet@within[Assuming[given,
      FullSimplify[If[isEquation, And @@ Thread[Flatten[{ReleaseHold[full[[{1}]]] - ReleaseHold[full[[{2}]]]}] == 0], ReleaseHold[full]]]], 8, $Aborted]];
    proved[] := If[assumState === "fine" || TrueQ[safely[]], answer["VERIFIED"], answer["UNSURE_ASSUMPTIONS"]];
    refuted[] := If[assumState === "fine" || safely[] === False, answer["FALSE"], answer["INCONCLUSIVE"]];
    If[circular, Return[answer["CIRCULAR"], Module]];
    If[assumState === "clash", Return[answer["CONTRADICTORY"], Module]];
    If[AbsoluteTime[] > stopAt, Return[answer["OUT_OF_TIME"], Module]];
    (* Route abstract non-commuting operator algebra to Engine A and abstract matrix/vector steps to Engine B.
       Also handle LLM plans that list commutator/anticommutator or matrix-property relations inside step.equations. *)
    With[{routed = Module[{eqExtra, origMatAssums = matAssumParts, localMatAssums, ncAssums, ncSyms, hasNC, declaredMatVec, hasAbstractMatrix, out = None},
      eqExtra = If[equationIn === Hold[], {},
        Flatten[If[Head[#] === And, List @@ #, {#}] & /@ (List @@ substitute[exact[equationIn]])]];
      If[! FreeQ[full, avgOf] && FreeQ[full, _Integrate | _Sum | _Product | _Limit | _Series | _D],
        Return[Block[{avgParts = Join[avgParts, Select[eqExtra, ! FreeQ[#, avgHeads] &]],
            matAssumParts = Join[origMatAssums, Select[eqExtra, FreeQ[#, avgHeads] && isMatOrOpAssumQ[#] &]],
            moreAssum = Select[eqExtra, FreeQ[#, avgHeads] && ! isMatOrOpAssumQ[#] &]},
          checkMatrix[full, isEquation, tolerance, plainAnswer, proved, refuted, start]], Module]];
      localMatAssums = Join[origMatAssums, Select[eqExtra, isMatOrOpAssumQ]];
      ncAssums = Select[localMatAssums, ! FreeQ[#, Alternatives @@ ncHeads] &];
      ncSyms = DeleteDuplicates@Flatten@Cases[ncAssums, (NonCommutativeMultiply | Commutator | Anticommutator)[args___] :> Cases[{args}, sym_ /; isName[sym] && ! MemberQ[domainNames, sym], {0, Infinity}], {0, Infinity}];
      hasNC = ! FreeQ[full, Alternatives @@ ncHeads] || (ncSyms =!= {} && ! FreeQ[full, Alternatives @@ ncSyms]);
      If[hasNC,
        matAssumParts = localMatAssums;
        out = checkNonCommutative[full, isEquation, tolerance, plainAnswer, proved, refuted, start, ""];
        matAssumParts = origMatAssums;
        Return[out, Module]];
      If[equationIn === Hold[] || ! FreeQ[eqExtra, Alternatives @@ matrixHeadsAll],
        declaredMatVec = DeleteDuplicates@Flatten@Join[
          Cases[localMatAssums, HoldPattern[Element[lhs_, _Matrices | _Vectors]] :> Cases[If[Head[lhs] === Alternatives || Head[lhs] === List, List @@ lhs, {lhs}], s_ /; isName[s]], {0, Infinity}],
          Cases[localMatAssums, quodMatProp[_, s_ /; isName[s]] :> {s}, {0, Infinity}]];
        hasAbstractMatrix = (declaredMatVec =!= {} && ! FreeQ[full, Alternatives @@ declaredMatVec]) ||
          ! FreeQ[full, _quodMatProp | HoldPattern[IdentityMatrix[_?isName]]] ||
          AnyTrue[Cases[full, (h_ /; MemberQ[matHeads, h])[args___] :> {args}, {0, Infinity}],
            Function[al, AnyTrue[al, isName[#] && ! MemberQ[domainNames, #] &] ||
              AnyTrue[Cases[al, _Plus | _Times, {0, Infinity}], Function[pt, ! FreeQ[pt, _Dot | _Transpose | _ConjugateTranspose | _Inverse | _MatrixExp]]]]];
        If[hasAbstractMatrix && FreeQ[full, _Integrate | _Sum | _Product | _Limit | _Series],
          matAssumParts = localMatAssums;
          out = checkMatrix[full, isEquation, tolerance, plainAnswer, proved, refuted, start];
          matAssumParts = origMatAssums]];
      out]},
      If[routed =!= None, Return[routed, Module]]];
    (* With equations, the check is one statement: they and the assumptions imply the claim. *)
    solving = equationIn =!= Hold[] && isEquation && isName[ReleaseHold[full[[{1}]]]];
    If[solving,
      If[AnyTrue[Range[Length[equationIn]], MatchQ[{held, Extract[equationIn, #, Hold]}, {Hold[a_, b_], Hold[a_ == b_] | Hold[b_ == a_]}] &],
        Return[answer["BY_ASSUMPTION"], Module]];
      name = ReleaseHold[full[[{1}]]];
      worked = Quiet@within[List @@ (Function[e, e, HoldAll] /@ substitute[exact[equationIn]]), 8, $Aborted];
      If[! ListQ[worked], worked = None; Return[answer["UNSOLVED"], Module]]];
    If[equationIn =!= Hold[] && tolerance === None,
      If[isEquation && held[[{1}]] === held[[{2}]], Return[answer["SAME_TEXT"], Module]];
      goal = If[isEquation, ReleaseHold[full[[{1}]]] == ReleaseHold[full[[{2}]]], ReleaseHold[full]];
      told = decide[Join[assumParts, If[solving, worked, {}]], goal];
      written = asWritten[If[solving, equationIn, Hold[]], If[isEquation, Replace[held, Hold[a_, b_] :> Hold[a == b]], held], Resolve];
      verdict = If[written === None, None, Quiet@within[ReleaseHold[Last[written]], 10, $Aborted]];
      If[MatchQ[verdict, True | False],
        statement = First[written]; asked = True,
        statement = shownText[told["ask"]]; verdict = Quiet@within[ReleaseHold[told["ask"]], 10, $Aborted]];
      decided = Switch[verdict, True, "True", False, "False", _, "Undecided"];
      If[decided === "True",
        (* Premises that can't hold together would imply anything. *)
        Return[Switch[within[holdTogether[{told["premise"]}], 6, "unknown"],
          "clash", answer["CONTRADICTORY"], "fine", proved[], _, answer["UNSURE_ASSUMPTIONS"]], Module]]];
    If[solving,
      found = solveFor[name, worked, ReleaseHold[full[[{2}]]],
        Cases[equationIn, HoldPattern[D[_, {v_, _}]] | HoldPattern[D[_, v_]] :> v, {0, Infinity}]];
      If[found === None, Return[answer["UNSOLVED"], Module]];
      solved = First[found]; eliminated = Prepend[Last[found], name];
      With[{solution = solved}, full = full /. Hold[_, r_] :> Hold[solution, r]]];
    If[! isEquation,
      If[equationIn === Hold[] && plainly[held /. matPredBack], Return[proved[], Module]];
      claim = ReleaseHold[full /. matPredBack];
      evalExpr = With[{c = claim, a = assum}, unheld[text[If[a === True, HoldForm[FullSimplify[c]], HoldForm[FullSimplify[c, a]]]]]];
      simp = Quiet@within[FullSimplify[claim, assum], 6, $Aborted];
      evalOut = If[simp === $Aborted, "$Aborted", text[simp]];
      If[TrueQ[simp] && equationIn === Hold[], working[Hold[]]];
      Return[Which[TrueQ[simp], proved[], simp === False, refuted[], True, answer["INCONCLUSIVE"]], Module]];
    (* Both sides written alike say nothing about the step. *)
    If[held[[{1}]] === held[[{2}]], Return[answer["SAME_TEXT"], Module]];
    (* Where solving gave the formula letter for letter, equations were used, so nothing is restated: it goes on to be judged, and a
       False statement still says at which values it fails. *)
    If[! solving && full[[{1}]] === full[[{2}]], Return[answer["BY_DEFINITION"], Module]];
    (* An integral or sum that takes Wolfram too long is left inert, for the numerical check. *)
    side[k_] := Quiet@within[Assuming[assum, ReleaseHold[full[[{k}]]]], 8, within[Assuming[assum, ReleaseHold[full[[{k}]] /. inert]], 3, $Aborted]];
    sides = {side[1], side[2]};
    If[MemberQ[sides, $Aborted], Return[answer["TIMEOUT"], Module]];
    {lhs, rhs} = sides;
    {numL, numR} = apart /@ (sides /. inert);
    rough = ! FreeQ[{numL, numR}, areaOf | sumOf | productOf];
    If[! FreeQ[{numL, numR} /. (areaOf | sumOf | productOf)[__] :> 1, $Failed | Indeterminate | ComplexInfinity | _DirectedInfinity],
      Return[answer["UNDEFINED"], Module]];
    If[Dimensions[Replace[lhs, Except[_List] :> 0]] =!= Dimensions[Replace[rhs, Except[_List] :> 0]] && ListQ[lhs] && ListQ[rhs],
      Return[answer["SHAPES"], Module]];
    If[AnyTrue[assumParts, MatchQ[#, Equal[lhs, rhs] | Equal[rhs, lhs]] &], Return[answer["BY_ASSUMPTION"], Module]];
    diff = Flatten[{lhs - rhs}];
    zero = And @@ Thread[diff == 0];
    If[tolerance === None,
      (* The step as written comes first, since it can be read and run as it stands. Where it isn't True, the sides are compared. *)
      If[equationIn === Hold[] && plainly[Replace[held, Hold[a_, b_] :> Hold[a == b]]], Return[proved[], Module]];
      evalExpr = With[{z = zero, a = assum}, unheld[text[If[a === True, HoldForm[FullSimplify[z]], HoldForm[FullSimplify[z, a]]]]]];
      simp = Quiet@within[FullSimplify[zero, assum], 6, $Aborted];
      evalOut = Which[simp === $Aborted, "$Aborted (tested numerically)", True, text[simp]];
      If[TrueQ[simp],
        If[solving || equationIn === Hold[], working[Hold[]]];
        Return[proved[], Module]];
      If[MatchQ[simp, ConditionalExpression[True, _]], holdsIf = Last[simp]]];
    (* What the assumptions say of each symbol. "open" ones have no domain stated; "signed" ones are real, of either sign. *)
    own = varsOf[{numL, numR}];
    (* A sum or product runs up to a whole number. *)
    counted = Intersection[own, varsOf[Cases[{numL, numR}, (sumOf | productOf)[_, ranges__] :> {ranges}, {0, Infinity}]]];
    vars = DeleteDuplicates@Join[own, varsOf[assumParts]];
    implied[c_] := Quiet@TimeConstrained[Simplify[c, assum], 1, c];
    reals = Select[vars, TrueQ[implied[Element[#, Reals]]] &];
    ints = Select[vars, MemberQ[counted, #] || TrueQ[implied[Element[#, Integers]]] &];
    negOnly = Select[vars, implied[# > 0] === False &];
    posOnly = Select[vars, implied[# < 0] === False &];
    open = Select[own, ! MemberQ[reals, #] && ! MemberQ[counted, #] &];
    signed = Select[own, MemberQ[reals, #] && ! MemberQ[counted, #] && ! MemberQ[negOnly, #] && ! MemberQ[posOnly, #] &];
    allowedQ[at_] := With[{met = Quiet[assum /. at]},
      met =!= False && FreeQ[met, (Less | LessEqual | Greater | GreaterEqual | Inequality)[___, _Complex, ___]]];
    draw[v_, flipped_, turned_] := If[MemberQ[ints, v], RandomInteger[{1, 7}],
        RandomReal[RandomChoice[{2, 1, 1} -> {{0.35, 4.65}, {0.02, 0.98}, {4., 20.}}]]] *
      Which[MemberQ[turned, v], Exp[I RandomReal[{-Pi, Pi}]], MemberQ[flipped, v] || MemberQ[negOnly, v], -1, True, 1];
    (* {agree, left, right} at a point, or None when it can't be told. Sides are compared by their own size, however small. Where
       that is unclear, as when large terms cancel or a side is zero, the difference is worked out again to 30 digits. *)
    compare[at_] := Module[{lv, rv, err, size, sharp, exactAt},
      If[rough,
        exactAt = at /. (s_ -> z_) :> (s -> Rationalize[z, 0]);
        {lv, rv} = Quiet@within[{atPoint[numL, exactAt], atPoint[numR, exactAt]}, 6, {None, None}];
        If[! AllTrue[Flatten[{lv, rv}], NumericQ], Return[None, Module]];
        err = Max[Abs[Flatten[{lv - rv}]]];
        size = If[tolerance === None, Quiet@within[sizeOf[numL, exactAt] + sizeOf[numR, exactAt], 6, None], Max[Abs[Flatten[{lv, rv}]]]];
        Return[If[NumericQ[size], {TrueQ[err <= If[tolerance === None, 10^-9, tolerance] * size], N[lv], N[rv]}, None], Module]];
      {lv, rv} = Quiet[{N[lhs /. at], N[rhs /. at]}];
      If[! AllTrue[Flatten[{lv, rv}], NumericQ], Return[None, Module]];
      err = Max[Abs[Flatten[{lv - rv}]]];
      size = Max[Abs[Flatten[{lv, rv}]]];
      If[! TrueQ[NumericQ[err] && NumericQ[size]], Return[None, Module]];
      If[tolerance =!= None, Return[{TrueQ[err <= tolerance * size], lv, rv}, Module]];
      If[TrueQ[err <= 10^-9 * size] && size > 0, Return[{True, lv, rv}, Module]];
      exactAt = at /. (s_ -> z_) :> (s -> Rationalize[z, 0]);
      sharp = Quiet@TimeConstrained[Block[{$MaxExtraPrecision = 300}, N[diff /. exactAt, 30]], 2, None];
      If[ListQ[sharp] && AllTrue[sharp, NumericQ],
        Return[{AllTrue[sharp, TrueQ[# == 0] || TrueQ[Abs[#] <= 10^-15 * size] &], lv, rv}, Module]];
      Which[TrueQ[err <= 10^-5 * size], {True, lv, rv}, size > 10^-8, {False, lv, rv}, True, None]];
    (* The random points are small, and a claim can hold there and fail further out, as |x - 30| == 30 - x does. So large values,
       and values past the numbers written in the step, are tried too. Only a difference that 30 digits confirm counts. *)
    farValues = With[{written = DeleteDuplicates@Abs@Cases[{lhs, rhs, assum},
          r_ /; (Head[r] === Integer || Head[r] === Rational) && 4 < Abs[r] < 10^5, {0, Infinity}]},
      Join[{37, 413}, Flatten[{# + 7/10, 3 #/2 + 1/10} & /@ Take[written, UpTo[4]]]]];
    exactly[at_] := Module[{x = at /. (s_ -> z_) :> (s -> Rationalize[z, 0]), l, r, err, size},
      {l, r} = Quiet@TimeConstrained[Block[{$MaxExtraPrecision = 2000}, {N[lhs /. x, 30], N[rhs /. x, 30]}], 1, {None, None}];
      If[! AllTrue[Flatten[{l, r}], NumericQ[#] && Precision[#] >= 20 &], Return[None, Module]];
      err = Max[Abs[Flatten[{l - r}]]];
      size = Max[Abs[Flatten[{l, r}]]];
      {TrueQ[err <= If[tolerance === None, 10^-9, tolerance] * size] || TrueQ[err == 0], N[l], N[r]}];
    farPoints[flips_] := Module[{count = 0, flipped, at, got, groups},
      groups = If[Length[vars] > 1, Prepend[List /@ vars, vars], {vars}];
      Do[
        If[bad === None,
          at = Table[v -> If[MemberQ[group, v] && ! MemberQ[counted, v],
              If[MemberQ[ints, v], Ceiling[value], value] * If[MemberQ[flipped, v] || MemberQ[negOnly, v], -1, 1],
              draw[v, flipped, {}]], {v, vars}];
          If[allowedQ[at],
            got = exactly[at];
            Which[got === None, Null, First[got], count++, True, bad = {at, flipped, got[[2]], got[[3]]}]]],
        {flipped, If[flips === {}, {{}}, {{}, flips}]}, {value, farValues}, {group, groups}];
      count];
    (* Counts the points where both sides agree and stops at the first where they don't. The symbols in "flips" are made
       negative one at a time, then together, then in random groups; those in "turned" take complex values. *)
    sample[flips_, turned_] := Module[{groups, count = 0, tries = 0, flipped, at, got},
      groups = If[flips === {}, {{}}, Join[List /@ flips, {flips}, Table[RandomSample[flips, RandomInteger[{1, Length[flips]}]], 3]]];
      within[
        While[bad === None && count < If[own === {}, 1, Max[If[rough, 4, 8], Length[groups]]] && tries < 120,
          tries++;
          flipped = groups[[Mod[tries - 1, Length[groups]] + 1]];
          at = (# -> draw[#, flipped, turned]) & /@ vars;
          If[allowedQ[at],
            got = compare[at];
            Which[got === None, Null, First[got], count++, True, bad = {at, flipped, got[[2]], got[[3]]}]]],
        If[rough, 12, 4], Null];
      If[bad === None && ! rough && turned === {} && own =!= {}, within[count += farPoints[flips], 4, Null]];
      count];
    point[] := <|"at" -> If[own === {}, "", StringRiffle[text /@ Select[bad[[1]], MemberQ[own, First[#]] &], ", "]],
      "leftValue" -> text[bad[[3]]], "rightValue" -> text[bad[[4]]]|>;
    (* The counterexample as an expression that can be run: test values and definitions bound by With around the two sides. Where
       there is a derivative or a limit, the values go in after the sides are formed, so that it still sees its variable. Rounder
       values are tried first. It is listed only after this very expression has given two numbers that differ; its values and numbers
       then replace the ones found by sampling. *)
    evidence[label_] := within[Module[{binding, sides, pair, round, at, values, late, make, run, precise, got, sharp, size, apartBy, tolerated, found = None},
      binding = Join[defs, Hold @@ eqRules];
      sides = If[solving, With[{s = solved}, held /. Hold[_, r_] :> Hold[s, r]], held];
      If[! FreeQ[{binding, sides}, e_ /; isIndexed[e]], Return[<||>, Module]];
      pair = Replace[sides, Hold[a_, b_] :> Hold[{a, b}]];
      late = ! FreeQ[{binding, sides}, D | Derivative | Dt | Limit | Series];
      tolerated = Which[tolerance =!= None, tolerance, rough || ! FreeQ[{binding, sides}, _Real], 10^-6, True, 10^-9];
      round[z_, step_] := step Round[Re[z]/step] + I step Round[Im[z]/step];
      make[inner_Hold, v_] := Module[{call, binds},
        call = If[late && v =!= {}, With[{w = v}, Replace[inner, Hold[N[p_, q___]] :> Hold[N[p /. w, q]]]], inner];
        call = bind[binding, call];
        If[call === None || late || v === {}, Return[call, Module]];
        binds = Join @@ (Replace[#, (s_ -> x_) :> Hold[s = x]] & /@ v);
        Replace[Join[binds, call], Hold[b__, last_] :> Hold[With[{b}, last]]]];
      Do[
        If[found === None,
          at = (First[#] -> round[Last[#], step]) & /@ bad[[1]];
          If[FreeQ[at, _ -> 0] && allowedQ[at],
            values = Select[at, MemberQ[own, First[#]] &];
            run = make[Replace[pair, Hold[p_] :> Hold[N[p]]], values];
            precise = make[Replace[pair, Hold[p_] :> Hold[N[p, 30]]], values];
            If[run =!= None,
              sharp = Quiet@within[ReleaseHold[precise], 4, None];
              If[MatchQ[sharp, {_, _}] && AllTrue[Flatten[sharp], NumericQ],
                size = Max[Abs[Flatten[sharp]]];
                apartBy = Max[Abs[Flatten[{First[sharp] - Last[sharp]}]]];
                If[TrueQ[apartBy > tolerated size],
                  got = Quiet@within[ReleaseHold[run], 4, None];
                  (* Where machine numbers would mislead, as when large terms cancel, the 30-digit form is shown instead. *)
                  If[! (MatchQ[got, {_, _}] && AllTrue[Flatten[got], NumericQ] && TrueQ[Max[Abs[Flatten[got - sharp]]] <= 10^-6 size]),
                    got = sharp; run = precise];
                  found = <|"at" -> StringRiffle[text /@ values, ", "], "leftValue" -> text[N[First[got]]], "rightValue" -> text[N[Last[got]]]|>;
                  list["differ", label, run, StringReplace[text[got], RegularExpression["`[0-9.]*"] -> ""]]]]]]],
        {step, {1, 1/10, 1/1000, 10^-6}}];
      Replace[found, None -> <||>]], 8, <||>];
    (* Holds only under a condition: the proof with it, and values without it at which the sides differ. *)
    qualified[missing_] := Module[{seen},
      conditionProof[lacking];
      seen = evidence["Both sides at test values without that condition"];
      Join[point[], missing, seen]];
    diagnose[] := If[rough || ListQ[lhs] || ListQ[rhs] || ! ValueQ[lhs] || ! ValueQ[rhs], <||>,
      within[Module[{ratio, delta, r0, candidates, hit, extra, tries, pts, ok},
        ratio = Quiet@within[FullSimplify[lhs/rhs, assum], 1.2, $Aborted];
        If[ratio =!= $Aborted && ratio =!= 0 && ratio =!= 1 && FreeQ[ratio, Alternatives @@ own] && TrueQ[NumericQ[ratio]],
          Return[<|"relation" -> "ratio", "factor" -> text[ratio], "factorTeX" -> tex[ratio]|>, Module]];
        delta = Quiet@within[FullSimplify[lhs - rhs, assum], 1.0, $Aborted];
        If[delta =!= $Aborted && delta =!= 0 && FreeQ[delta, Alternatives @@ own] && TrueQ[NumericQ[delta]],
          Return[<|"relation" -> "offset", "offset" -> text[delta], "offsetTeX" -> tex[delta]|>, Module]];
        If[TrueQ[NumericQ[bad[[3]]] && NumericQ[bad[[4]]] && bad[[3]] != 0 && bad[[4]] != 0],
          r0 = N[bad[[3]]/bad[[4]]];
          candidates = {-1, 2, -2, 1/2, -1/2, 4, 1/4, Pi, -Pi, 1/Pi, 2 Pi, -2 Pi, 1/(2 Pi), I, -I};
          hit = SelectFirst[candidates, TrueQ[Abs[r0 - N[#]] <= 10^-7 Max[1., Abs[N[#]]]] &, None];
          If[hit =!= None,
            extra = 0; tries = 0; ok = True;
            While[extra < 2 && tries < 20 && ok,
              tries++;
              pts = (# -> draw[#, {}, {}]) & /@ vars;
              If[allowedQ[pts],
                With[{ev = Quiet[{N[lhs /. pts], N[rhs /. pts]}]},
                  If[AllTrue[ev, NumericQ] && ev[[2]] != 0,
                    If[TrueQ[Abs[ev[[1]]/ev[[2]] - N[hit]] <= 10^-6 Max[1., Abs[N[hit]]]], extra++, ok = False]]]]];
            If[ok && extra >= 2, Return[<|"relation" -> "ratio", "factor" -> text[hit], "factorTeX" -> tex[hit]|>, Module]]]];
        <||>], 2, <||>]];
    under[conds_] := With[{proved = SelectFirst[conds, TrueQ[Quiet@within[FullSimplify[zero, assum && #], 2, False]] &, None]},
      With[{shown = If[proved === None, Last[conds], proved]},
        lacking = shown;
        <|"condition" -> text[shown], "conditionTeX" -> tex[shown], "conditionProved" -> (proved =!= None)|>]];
    (* True under a condition: values without it are looked for, to show what goes wrong there. *)
    If[holdsIf =!= None,
      sample[{}, {}];
      If[bad === None && signed =!= {}, sample[signed, {}]];
      If[bad === None && open =!= {}, sample[Join[open, signed], {}]];
      If[bad === None && open =!= {}, sample[signed, open]];
      conditionProof[holdsIf];
      If[bad =!= None, evidence["Both sides at test values without that condition"]];
      Return[answer["HOLDS_IF", <|"condition" -> text[holdsIf], "conditionTeX" -> tex[holdsIf]|>], Module]];
    (* 1. Positive values, unless an assumption makes a symbol negative. *)
    okPos = sample[{}, {}];
    If[bad =!= None, Return[answer["COUNTEREXAMPLE", Join[point[], diagnose[], evidence["Both sides at test values where they differ"]]], Module]];
    (* 2. Both signs, for symbols stated to be real: a mismatch there breaks what the step claims. *)
    If[signed =!= {}, okSigned = sample[signed, {}]];
    If[bad =!= None, Return[answer["COUNTEREXAMPLE",
      Join[point[], diagnose[], evidence["Both sides at test values where they differ"], If[okPos == 0, <||>, under[{And @@ (# >= 0 & /@ bad[[2]]), And @@ (# > 0 & /@ bad[[2]])}]]]], Module]];
    (* 3. Negative, then complex values for symbols with no domain stated: a mismatch means that an assumption is missing. *)
    If[open =!= {}, okReal = sample[Join[open, signed], {}]];
    If[bad =!= None, Return[If[okPos + okSigned == 0, answer["COUNTEREXAMPLE", Join[point[], evidence["Both sides at test values where they differ"]]],
      With[{blamed = Replace[Select[bad[[2]], MemberQ[open, #] &], {} -> bad[[2]]]},
        answer["CONDITIONAL", qualified[under[{And @@ (# >= 0 & /@ blamed), And @@ (# > 0 & /@ blamed)}]]]]], Module]];
    If[open =!= {}, okComplex = sample[signed, open]];
    If[bad =!= None, Return[If[okPos + okSigned + okReal == 0, answer["COUNTEREXAMPLE", Join[point[], evidence["Both sides at test values where they differ"]]],
      answer["CONDITIONAL", qualified[under[{And @@ (Element[#, Reals] & /@ open)}]]]], Module]];
    result = okPos + okSigned + okReal + okComplex;
    Which[
      simp === False, refuted[],
      result > 0, answer["NUMERIC_OK", <|"points" -> result, "only" -> Which[
        (signed =!= {} && okSigned == 0) || (open =!= {} && okReal == 0), "positive",
        open =!= {} && okComplex == 0, "real", True, ""]|>],
      True, answer["INCONCLUSIVE"]]];

  (* The definitions and assumptions as Wolfram reads them, set as maths, so that what is listed is what was used. *)
  shownDef[HoldComplete[s_ :> Function[{args___}, body_]]] := TeXForm[HoldForm[s[args] == body]];
  shownDef[HoldComplete[s_ :> value_]] := TeXForm[HoldForm[s == value]];
  results = BlockRandom[SeedRandom[1]; checkOne @@ #] & /@ (steps /. {Hold[a_ == b_], None, rest___} :> {Hold[a, b], None, rest});
  results = MapAt[Join[#, <|
      "defsTeX" -> Table[ToString[shownDef[Extract[defsIn, i, HoldComplete]]], {i, Length[defsIn]}],
      "assumTeX" -> Table[ToString[TeXForm[Extract[givenIn, i, HoldForm]]], {i, Length[givenIn]}]|>] &, results, 1];
  FromCharacterCode[ToCharacterCode[ExportString[results, "RawJSON", "Compact" -> True]], "UTF-8"]
];
