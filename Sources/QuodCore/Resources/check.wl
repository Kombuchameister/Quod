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
  {defs, given, steps, subs, loose, running, atoms, named, isIndexed, indexedHeads, exact, isName, rules, eqRules, substitute, circular, assumParts, assum, varsOf, symHead, dummy, domainNames, hidden = {}, stopAt, within, unknownQ, holdTogether, assumState, trusted, oneOf,
   inert, areaOf, sumOf, productOf, apart, atPoint, sizeOf, tex, text, checkOne, shownDef, results, solveFor, decide, asWritten, shownText},
  symHead = Head[Unevaluated[dummy]];
  (* A subscripted name such as Subscript[w, 0] is a name of its own: putting in a value for w, or differentiating by w, must not
     touch it. So each gets a fresh symbol here, and its own name back when shown. One with a running index, as in a sum, keeps it. *)
  subs = DeleteDuplicates@Cases[{defsIn, givenIn, stepsIn}, _Subscript, {0, Infinity}, Heads -> True];
  loose = DeleteDuplicates@Cases[{defsIn, givenIn, stepsIn} /. _Subscript :> 1, s_ /; Head[Unevaluated[s]] === symHead :> Hold[s], {0, Infinity}];
  running = DeleteDuplicates[First /@ Select[subs, ! FreeQ[List @@ Rest[#], s_ /; Head[Unevaluated[s]] === symHead && MemberQ[loose, Hold[s]]] &]];
  atoms = Join[
    Map[With[{sub = #, fresh = Module[{s}, s]}, sub -> fresh] &, Select[subs, ! MemberQ[running, First[#]] &]],
    Map[With[{base = #, fresh = Module[{s}, s]}, Subscript[base, label__] :> fresh[label]] &, running]];
  {defs, given, steps} = {defsIn, givenIn, stepsIn} /. atoms;
  named[e_] := e //. (atoms /. {(a_ -> b_) :> (b -> a), (Verbatim[RuleDelayed][Subscript[base_, __], fresh_[__]]) :> (fresh[l__] :> Subscript[base, l])});
  tex[h_] := Quiet@Check[StringTake[ToString[TeXForm[named[h]]], UpTo[6000]], ""];
  text[e_] := StringTake[StringReplace[ToString[named[e] /. {areaOf -> "Integrate", sumOf -> "Sum", productOf -> "Product"}, InputForm],
      {"\"Integrate\"[" -> "Integrate[", "\"Sum\"[" -> "Sum[", "\"Product\"[" -> "Product["}], UpTo[3000]];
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
    NonPositiveIntegers, PositiveRationals, NegativeRationals, NonNegativeRationals, NonPositiveRationals};
  varsOf[expr_] := Join[
    DeleteDuplicates@Cases[{expr}, e_ /; isIndexed[e], {0, Infinity}],
    DeleteDuplicates@Cases[{expr} /. e_ /; isIndexed[e] :> 1,
      s_ /; Head[Unevaluated[s]] === symHead && ! NumericQ[s] && ! MemberQ[domainNames, s] && ! MemberQ[hidden, s], {0, Infinity}]];
  assumParts = If[circular, {}, DeleteCases[List @@ substitute[exact[given]], True]];
  assumParts = Flatten[If[Head[#] === And, List @@ #, {#}] & /@ assumParts];
  assum = If[assumParts === {}, True, And @@ assumParts];
  (* Quod stops a script at 90 seconds, so everything here ends before that. *)
  stopAt = AbsoluteTime[] + 75;
  within = Function[{work, seconds, otherwise}, TimeConstrained[work, Max[0.05, Min[seconds, stopAt - AbsoluteTime[]]], otherwise], HoldAll];
  (* Can the assumptions hold together at all? If not, everything would follow from them. Each value of an unknown function, such as
     f[x], stands as a symbol of its own, with f[x] == f[y] wherever x == y, so "clash" is certain. "unknown" when Wolfram can't tell. *)
  unknownQ[e_] := ! AtomQ[e] && ! isIndexed[e] && With[{h = Head[e]}, If[Head[h] === symHead, ! NameQ["System`" <> ToString[h]], Head[h] =!= Function]];
  holdTogether[parts_] := Module[{values, names, plain, links, all, vs, found},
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
  assumState = If[circular || assumParts === {}, "fine", within[holdTogether[assumParts], 2, "unknown"]];
  If[assumState === "unknown" && TrueQ[within[AnyTrue[Subsets[assumParts, {1, 3}], holdTogether[#] === "clash" &], 3, False]], assumState = "clash"];
  (* Where that stays unknown, a proof may rest only on the assumptions that Wolfram can confirm together. *)
  trusted = {};
  If[assumState === "unknown", within[
    Do[If[within[holdTogether[Append[trusted, oneOf]], 1, "unknown"] === "fine", AppendTo[trusted, oneOf]], {oneOf, assumParts}], 3, Null]];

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
  (* The statement as written: the listed definitions bound by With, everything else listed as the condition, and the claim as what
     they are to imply. Nothing is substituted or rearranged beforehand, so each listed line stands in it. Gives the statement as
     text and held, or None where Wolfram couldn't quantify it: an unknown function, a transform or a decimal. *)
  asWritten[conditions_Hold, goals_Hold] := Module[{listed, premise, goal, names, bound, levels, evaluated, variables, body, binds, label},
    {listed, premise, goal} = {defs, conditions, goals};
    (* A subscripted name went under a symbol of its own; it is shown as its letters, w0 for Subscript[w, 0]. *)
    names = Cases[atoms, (sub_Subscript -> fresh_) :> (ToString[fresh] -> StringJoin[ToString /@ (List @@ sub)])];
    If[! AllTrue[Range[Length[listed]], MatchQ[Extract[listed, {#}, HoldComplete], HoldComplete[(s_ /; Head[Unevaluated[s]] === symHead) :> _]] &] ||
        ! FreeQ[{listed, premise, goal}, _Real] || ! FreeQ[{listed, premise, goal}, e_ /; isIndexed[e]], Return[None, Module]];
    bound = Table[Extract[listed, {i, 1}], {i, Length[listed]}];
    levels = Table[1, {Length[listed]}];
    Do[levels = Table[1 + Max[0, Pick[levels, Table[i =!= j && ! FreeQ[Extract[listed, {i, 2}, HoldComplete], bound[[j]]], {j, Length[bound]}]]],
      {i, Length[listed]}], {Length[listed]}];
    evaluated = Quiet@within[List @@ (Function[e, e, HoldAll] /@ Nest[# /. List @@ listed &, Join[premise, goal], Length[listed]]), 8, $Aborted];
    If[! ListQ[evaluated] || ! FreeQ[evaluated, e_ /; MatchQ[e, _FourierTransform | _LaplaceTransform] || unknownQ[e]], Return[None, Module]];
    variables = varsOf[evaluated];
    goal = Replace[goal, Hold[first_, more__] :> Hold[And[first, more]]];
    body = With[{v = variables}, If[Length[premise] == 0,
      Replace[Join[Hold[v], goal], Hold[u_, g_] :> Hold[Resolve[ForAll[u, g]]]],
      Replace[Join[Hold[v], If[Length[premise] == 1, premise, Replace[premise, Hold[p__] :> Hold[And[p]]]], goal],
        Hold[u_, p_, g_] :> Hold[Resolve[ForAll[u, p, g]]]]]];
    Do[
      binds = Join @@ Table[Replace[Extract[listed, {i}, HoldComplete], HoldComplete[s_ :> value_] :> Hold[s = value]],
        {i, Flatten[Position[levels, label]]}];
      body = Replace[Join[binds, body], Hold[b__, inner_] :> Hold[With[{b}, inner]]],
      {label, Max[0, levels], 1, -1}];
    {StringReplace[StringTake[Replace[body, Hold[x_] :> ToString[Unevaluated[x], InputForm]], UpTo[6000]],
      Reverse@SortBy[names, StringLength[First[#]] &]], body}];
  shownText[held_Hold] := StringTake[Replace[named[held], Hold[x_] :> ToString[Unevaluated[x], InputForm]], UpTo[6000]];
  checkOne[held_Hold, tolerance_, equationIn_Hold : Hold[]] := Module[
    {solved = None, worked = None, name, found, solving, goal, told = None, written, verdict, statement = "", decided = "", evalExpr = "", evalOut = "", asked = False, eliminated = {}, plainAnswer, failsAt, proved, refuted, safely, side, numL, numR, rough, counted, answer, isEquation, full, start = AbsoluteTime[], sides, lhs, rhs, diff, zero, simp, own, vars, implied, reals, ints, negOnly, posOnly,
      signed, open, draw, compare, sample, allowedQ, point, diagnose, under, bad = None, okPos = 0, okSigned = 0, okReal = 0, okComplex = 0, claim, result},
    isEquation = Length[held] == 2;
    full = substitute[exact[held]];
    plainAnswer[tag_, extra_] := Join[<|"tag" -> tag,
      "statement" -> statement, "decided" -> decided, "asWritten" -> asked,
      "evaluated" -> evalExpr, "evaluatedResult" -> evalOut,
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
      <|"condition" -> text[condition], "conditionTeX" -> tex[condition]|>];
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
      written = asWritten[If[solving, Join[given, equationIn], given],
        If[isEquation, Replace[held, Hold[a_, b_] :> Hold[a == b]], held]];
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
      claim = ReleaseHold[full];
      evalExpr = With[{c = claim, a = assum}, text[If[a === True, HoldForm[FullSimplify[c]], HoldForm[FullSimplify[c, a]]]]];
      simp = Quiet@within[FullSimplify[claim, assum], 6, $Aborted];
      evalOut = If[simp === $Aborted, "$Aborted", text[simp]];
      Return[Which[TrueQ[simp], proved[], simp === False, refuted[], True, answer["INCONCLUSIVE"]], Module]];
    (* Both sides written alike say nothing about the step. *)
    If[held[[{1}]] === held[[{2}]], Return[answer["SAME_TEXT"], Module]];
    If[full[[{1}]] === full[[{2}]], Return[answer["BY_DEFINITION"], Module]];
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
      evalExpr = With[{z = zero, a = assum}, text[If[a === True, HoldForm[FullSimplify[z]], HoldForm[FullSimplify[z, a]]]]];
      simp = Quiet@within[FullSimplify[zero, assum], 6, $Aborted];
      evalOut = Which[simp === $Aborted, "$Aborted (tested numerically)", True, text[simp]];
      If[TrueQ[simp], Return[proved[], Module]];
      If[MatchQ[simp, ConditionalExpression[True, _]],
        Return[answer["HOLDS_IF", <|"condition" -> text[Last[simp]], "conditionTeX" -> tex[Last[simp]]|>], Module]]];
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
      count];
    point[] := <|"at" -> If[own === {}, "", StringRiffle[text /@ Select[bad[[1]], MemberQ[own, First[#]] &], ", "]],
      "leftValue" -> text[bad[[3]]], "rightValue" -> text[bad[[4]]]|>;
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
        <|"condition" -> text[shown], "conditionTeX" -> tex[shown], "conditionProved" -> (proved =!= None)|>]];
    (* 1. Positive values, unless an assumption makes a symbol negative. *)
    okPos = sample[{}, {}];
    If[bad =!= None, Return[answer["COUNTEREXAMPLE", Join[point[], diagnose[]]], Module]];
    (* 2. Both signs, for symbols stated to be real: a mismatch there breaks what the step claims. *)
    If[signed =!= {}, okSigned = sample[signed, {}]];
    If[bad =!= None, Return[answer["COUNTEREXAMPLE",
      Join[point[], diagnose[], If[okPos == 0, <||>, under[{And @@ (# >= 0 & /@ bad[[2]]), And @@ (# > 0 & /@ bad[[2]])}]]]], Module]];
    (* 3. Negative, then complex values for symbols with no domain stated: a mismatch means that an assumption is missing. *)
    If[open =!= {}, okReal = sample[Join[open, signed], {}]];
    If[bad =!= None, Return[If[okPos + okSigned == 0, answer["COUNTEREXAMPLE", point[]],
      With[{blamed = Replace[Select[bad[[2]], MemberQ[open, #] &], {} -> bad[[2]]]},
        answer["CONDITIONAL", Join[point[], under[{And @@ (# >= 0 & /@ blamed), And @@ (# > 0 & /@ blamed)}]]]]], Module]];
    If[open =!= {}, okComplex = sample[signed, open]];
    If[bad =!= None, Return[If[okPos + okSigned + okReal == 0, answer["COUNTEREXAMPLE", point[]],
      answer["CONDITIONAL", Join[point[], under[{And @@ (Element[#, Reals] & /@ open)}]]]], Module]];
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
