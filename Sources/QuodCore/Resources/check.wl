(* Quod's checker. Paste it with the call below it into Mathematica to repeat a check: this is the script Quod ran.
   quodCheck[definitions, assumptions, steps]     (and, if given, the seconds it may take). A step's claim that is an equation is checked as its two sides.
     definitions  Hold[symbol :> value, ...], replaced in everything before anything is evaluated
     assumptions  Hold[predicate, ...]
     steps        {{Hold[left, right], tolerance or None} or {Hold[claim], None}, ...}
                  {Hold[name, formula], None, Hold[equation, ...]} asks whether the assumptions and these equations imply
                  name == formula for all values. Unless the answer is True, the equations are solved for the name to show what
                  comes out instead.
   Random draws are seeded, so a repeat gives the same answer. *)
(* Letters to show for a size that nothing names. They stand here because all plain letters are local names inside the checker. *)
quodLetters[] := {n, m, k, p, q, r};
(* Letters for what a sum runs over, where its own letter would be mixed up with another. *)
quodCounters[] := {j, i, k, l, m, n, s, u, v, w};

(* A definition of an indexed quantity, G[t_] with its index marked, holds for every index. It is written out here for each index that
   the context (which comes first in others), the step and the other definitions name, so that the rest deals with definitions of single names only.
   Another index counts as one where its letters stand elsewhere too, on their own: F in E_F is a label, and so is "kin", so these stay
   names of their own. So does an index for which the context gives a value of its own. A definition by the quantity itself at another
   index, as in V[t] = r[t] + V[t + 1], is followed a few times only: what is left is the same on both sides. *)
quodIndexed[defsIn_Hold, others_List] := Module[
  {symHead, dummy, marked, letters, occurs, general, places, unmarked, loose, countsAs, find, own, binders, boundIn, unused, renamed, write, named, leadsTo, recursive, counted, level, follows, fixed, extra = {}, done, queue, now, at, made, circles},
  marked = Verbatim[Pattern][_, Verbatim[Blank][]];
  places = Select[Range[Length[defsIn]], MatchQ[Extract[defsIn, {#, 1}, HoldComplete], HoldComplete[_Subscript]] && ! FreeQ[Extract[defsIn, {#, 1}, HoldComplete], marked] &];
  If[places === {}, Return[defsIn, Module]];
  symHead = Head[Unevaluated[dummy]];
  letters[x_] := DeleteDuplicates@Cases[x, s_ /; Head[Unevaluated[s]] === symHead && ! NameQ["System`" <> ToString[Unevaluated[s]]] :> HoldComplete[s], {0, Infinity}, Heads -> True];
  occurs[x_] := DeleteDuplicates@Cases[x, s_Subscript :> HoldComplete[s], {0, Infinity}, Heads -> True];
  unmarked[parts_] := Replace[parts /. Verbatim[Pattern][x_, _] :> x, {x___} :> HoldComplete[Subscript[x]]];
  (* For each place: the base and its indices, of which some are marked, and the value. *)
  general = Association[Function[place, place -> {List @@ Extract[defsIn, {place, 1}], Extract[defsIn, {place, 2}, HoldComplete]}] /@ places];
  loose = Union[letters[{defsIn, others} /. _Subscript -> 1], letters[Cases[Values[general][[All, 1]], marked, Infinity] /. Verbatim[Pattern][x_, _] :> x]];
  countsAs[x_] := FreeQ[x, _String | _List | _Rule] && SubsetQ[loose, letters[x /. _Subscript -> 1]];
  (* The place of the definition that an indexed name goes by, and what stands there for each marked index. *)
  find[HoldComplete[name_]] := Module[{parts = List @@ (HoldComplete /@ Replace[HoldComplete[name], HoldComplete[Subscript[x___]] :> Hold[x]]), place},
    place = SelectFirst[places, Function[p, With[{form = general[p][[1]]},
      Length[form] === Length[parts] && AllTrue[Range[Length[form]], MatchQ[form[[#]], marked] || HoldComplete @@ {form[[#]]} === parts[[#]] &]]], None];
    If[place === None, None, {place, Pick[MapThread[If[MatchQ[#1, marked], First[#1] -> #2, 0] &, {general[place][[1]], parts}], MatchQ[#, marked] & /@ general[place][[1]]]}]];
  own[binds_] := AllTrue[binds, HoldComplete @@ {First[#]} === Last[#] &];
  (* What a sum, an integral or a function in the value runs over may be neither the index nor a name that is put in for it. *)
  binders = Sum | Product | Integrate | NSum | NProduct | NIntegrate | Table | Function | ForAll | Exists | Limit;
  boundIn[held_] := Replace[held, {
    HoldComplete[(Function | ForAll | Exists)[names_, _, ___]] :> letters[HoldComplete[names]],
    HoldComplete[Limit[_, name_ -> _, ___]] :> {HoldComplete[name]},
    HoldComplete[(Sum | Product | Integrate | NSum | NProduct | NIntegrate | Table)[_, ranges__]] :> Cases[HoldComplete[ranges], {name_, ___} :> HoldComplete[name], {1}],
    _ -> {}}];
  unused = Join[Select[quodCounters[], FreeQ[{defsIn, others}, #] &], Table[Module[{counter}, counter], {40}]];
  renamed[body_, taken_] := Module[{to = body, spot, clash},
    While[
      clash = {};
      spot = SelectFirst[Position[to, binders[___]], Function[p, (clash = Intersection[boundIn[Extract[to, p, HoldComplete]], taken]) =!= {}], None];
      spot =!= None,
      With[{old = First[clash], new = First[unused]},
        unused = Rest[unused];
        to = Replace[Replace[old, HoldComplete[o_] :> (Extract[to, spot, HoldComplete] /. o -> new)], HoldComplete[inside_] :> ReplacePart[to, spot :> inside]]]];
    to];
  write[{place_, binds_}, name_] := Module[{body = general[place][[2]]},
    If[! own[binds],
      body = renamed[body, Union[letters[Last /@ binds], HoldComplete @@ {First[#]} & /@ binds]];
      body = body /. (Function[b, With[{from = First[b]}, Replace[Last[b], HoldComplete[to_] :> (from :> to)]]] /@ binds);
      (* t + 1 + 1 is the index t + 2. *)
      body = body /. x_Subscript :> With[{same = x}, same /; True]];
    Replace[{name, body}, {HoldComplete[x_], HoldComplete[y_]} :> If[own[binds], Hold[x :> y], Hold[HoldPattern[x] :> y]]]];
  (* The definitions that come back to themselves. *)
  named[x_] := DeleteDuplicates[First /@ DeleteCases[find /@ occurs[x], None]];
  leadsTo = named[Last[#]] & /@ general;
  recursive = Select[places, Function[p, MemberQ[FixedPoint[Union[#, Flatten[Lookup[leadsTo, #]]] &, leadsTo[p]], p]]];
  fixed = Join @@ Table[If[MemberQ[places, at], With[{name = unmarked[general[at][[1]]]}, write[{at, Last[find[name]]}, name]], Extract[defsIn, {at}, Hold]], {at, Length[defsIn]}];
  done = Join[Cases[List @@ (HoldComplete /@ fixed), HoldComplete[Verbatim[RuleDelayed][s_Subscript, _]] :> HoldComplete[s]],
    Cases[First[others], HoldPattern[(s_Subscript == _) | (_ == s_Subscript)] :> HoldComplete[s], {1}],
    Cases[First[others], HoldPattern[And[___, (s_Subscript == _) | (_ == s_Subscript), ___]] :> HoldComplete[s], {1}]];
  counted = Union @@ (boundIn /@ Cases[{defsIn, others}, x : binders[___] :> HoldComplete[x], {0, Infinity}]);
  (* From an index of plain numbers it goes on to the first values, from t only to its next neighbours, and in no case over a counter. *)
  follows[binds_, level_] := Intersection[letters[Last /@ binds], counted] === {} && level <= If[letters[Last /@ binds] === {}, 12, 3];
  queue = {#, 0} & /@ occurs[others];
  queue = Join[queue, {#, 1} & /@ occurs[Table[Extract[defsIn, {at, 2}, HoldComplete], {at, Length[defsIn]}]]];
  While[queue =!= {} && Length[extra] < 200,
    {now, level} = First[queue]; queue = Rest[queue];
    If[MemberQ[done, now], Continue[]];
    AppendTo[done, now];
    at = find[now];
    If[at === None || own[Last[at]] || ! AllTrue[Last /@ Last[at], countsAs], Continue[]];
    If[MemberQ[recursive, First[at]] && ! follows[Last[at], level], Continue[]];
    made = write[at, now];
    (* A first value that the rule does not give, as a[0] = a[-1]/0. *)
    If[MemberQ[recursive, First[at]] && letters[Last /@ Last[at]] === {} && ! FreeQ[Quiet[TimeConstrained[Extract[made, {1, 2}], 1, 0]], Indeterminate | _DirectedInfinity], Continue[]];
    AppendTo[extra, made];
    queue = Join[queue, {#, level + 1} & /@ occurs[Extract[made, {1, 2}, HoldComplete]]]];
  made = Join[fixed, Sequence @@ extra];
  circles[held_] := With[{all = List @@ held}, AnyTrue[all[[All, 1]], ! FreeQ[Nest[# /. all &, Hold[#] /. all, Length[all]], #] &]];
  If[circles[made] && ! circles[fixed], fixed, made]];

(* Conditions on what a sum, product or integral runs over that Wolfram would not use, as in Product[f[j], {j, 0, n}, Assumptions -> j != k]:
   the option is not part of the range, so this runs over every j. One that the range implies does no harm. Each as a Hold. *)
quodLeftOut[held_] := Module[{ranges, over, asked, within, v, lo, hi, c, h, more},
  DeleteDuplicates[Join @@ Cases[held, (h : Sum | Product | Integrate | NSum | NProduct | NIntegrate)[_, more__] :> (
      ranges = Cases[HoldComplete[more], ({v_, lo_, hi_, ___} | Verbatim[Condition][{v_, lo_, hi_, ___}, _]) :> {v, lo, hi}, {1}];
      over = Union[ranges[[All, 1]], Cases[HoldComplete[more], {v_, _} :> v, {1}]];
      asked = Join[
        Cases[HoldComplete[more], (Rule | RuleDelayed)[Assumptions, c_] :> Hold[c], {1}],
        Cases[HoldComplete[more], Verbatim[Condition][_, c_] :> Hold[c], {1}],
        Cases[HoldComplete[more], c : (_Unequal | _Less | _LessEqual | _Greater | _GreaterEqual | _Inequality | _And | _Or | _Not) :> Hold[c], {1}]];
      asked = Select[asked //. Hold[a___, And[b__] | {b__}, d___] :> Hold[a, b, d], ! FreeQ[#, Alternatives @@ over] &];
      asked = Flatten[Function[one, Table[Extract[one, {i}, Hold], {i, Length[one]}]] /@ asked];
      within = And @@ (If[MemberQ[{Integrate, NIntegrate}, h], #[[2]] < #[[1]] < #[[3]], #[[2]] <= #[[1]] <= #[[3]] && Element[#[[1]], Integers]] & /@ ranges);
      Select[asked, ! FreeQ[#, Alternatives @@ over] && ! TrueQ[Quiet@TimeConstrained[Simplify[ReleaseHold[#], within], 1, False]] &]), {0, Infinity}, Heads -> True]]];

(* The last line of names are the ones its loops run over. A loop that isn't local would take its name from the paper: "a -> 2" in a
   list that a itself runs through refers to itself without end. *)
quodCheck[defsIn_Hold, givenIn_Hold, stepsIn_List, timeShare_: 75, fields_: True] := Module[
  {defs, defsAll, given, steps, partsOf, partsKnown = <||>, placedAt = None, subs, loose, running, atoms, named, isIndexed, indexedHeads, exact, isName, rules, eqRules, substitute, circular, assumParts, scalarAssumParts, matAssumParts, assum, scalarAssum, varsOf, symHead, dummy, domainNames, hidden = {}, stopAt, within, unknownQ, holdTogether, assumState, trusted, oneOf,
   matPredMap, matPredRules, matPredBack, quodMatProp, ncProd, matHeads, opHeads, ncHeads, matrixHeadsAll,
   isMatOrOpAssumQ, checkMatAssumClash, extractMatSpecs, checkNonCommutative, checkMatrix,
   inert, areaOf, sumOf, productOf, endless, endless1, settled, apart, atPoint, sizeOf, tex, text, checkOne, shownDef, results, solveFor, decide, asWritten, shownText, bind, worded,
   dimsNamed, madeSizes = {}, avgOf, avgHeads, avgParts, moreAssum = {}, laws, lawSaid, haarNames, plainSteps, arranged, byLaws, byLaws1, alone, endAt, lettersOf, sumParts, lostParts, leftOut, unmade, sized, bySize, differing, byOrder, alone1, equationsIn, caseValues, tryCases, unsupportedOf, freedOf, scaled, factorOf, outcomesOf, asOutcomes, worldOf, byWorld, asWorld, asWorld1, inPlace, lawRange, applied, mapped, patient, patientHeads, partwise,
   rateOf, rateTable = <||>, matrixNames = {}, laterNames = {}, trackMatrices, realNamed, ofRandom, isEvent, densities = {}, checkDensity, givenThat,
   a, app, arg, at, attempt, branch, choice, e, entry, f, flipped, group, i, inner, j, k, ka, kb, l, label, m, n, nxt, one, op, outcome, p, part, q, r, s, s1, seed, shape, step, t, term, trial, u, v, value, w, x},
  If[fields, With[{answer = Quiet@quodFields[defsIn, givenIn, stepsIn, timeShare]}, If[StringQ[answer], Return[answer, Module]]]];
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
  defsAll = quodIndexed[defsIn, {givenIn, stepsIn}];
  subs = DeleteDuplicates@Cases[{defsAll, givenIn, stepsIn}, _Subscript, {0, Infinity}, Heads -> True];
  loose = DeleteDuplicates@Cases[{defsAll, givenIn, stepsIn} /. _Subscript :> 1, s_ /; Head[Unevaluated[s]] === symHead :> Hold[s], {0, Infinity}];
  running = DeleteDuplicates[First /@ Select[subs, ! FreeQ[List @@ Rest[#], s_ /; Head[Unevaluated[s]] === symHead && MemberQ[loose, Hold[s]]] &]];
  atoms = Join[
    Map[With[{sub = #, fresh = Module[{s}, s]}, sub -> fresh] &, Select[subs, ! MemberQ[running, First[#]] &]],
    Map[With[{base = #, fresh = Module[{s}, s]}, Subscript[base, label__] :> fresh[label]] &, running]];
  (* The name r[t + 1] is found as r[1 + t], as Wolfram sorts it. *)
  {defs, given, steps} = {defsAll, givenIn, stepsIn} /. sub_Subscript /; ! MemberQ[running, First[Unevaluated[sub]]] :> With[{sorted = sub}, sorted /; True] /. atoms;
  given = given /. matPredRules;
  steps = steps /. matPredRules;
  (* An argument of a definition that is no plain name, as in F[Subscript[q, t]], gets one: Function takes nothing else. *)
  defs = Join[Hold[], Sequence @@ Table[Module[{odd = Cases[Extract[defs, i, Hold], Verbatim[Function][ps_List, _] :> Select[ps, ! AtomQ[#] &], {2}]},
    Extract[defs, i, Hold] /. (# -> Module[{argument}, argument] & /@ Flatten[odd, 1])], {i, Length[defs]}]];
  (* p[x | y], or p[x \[Conditioned] y], is another function than p[x, y]. The number says after which argument the bar stands. *)
  With[{own = Cases[defs, Verbatim[RuleDelayed][name_, _] :> name, {1}]},
    {defs, given, steps} = {defs, given, steps} //. (f_[x___, (Alternatives | Conditioned)[a_, b_], y___] /; Length[{x}] < 3 && ! MemberQ[own, f] &&
        (f === Pi || Head[f] === symHead && ! NameQ["System`" <> ToString[f]] || ! AtomQ[f] && Head[Head[f]] === symHead && Head[f] =!= givenThat && ! NameQ["System`" <> ToString[Head[f]]])) :>
      With[{at = Length[{x}] + 1}, givenThat[f, at][x, a, b, y] /; True]];
  (* "x \[Distributed] NormalDistribution[m, s]" among the assumptions is no condition that values could be tested for. It says that x
     is random, what its averages are and what its parameters must be, so it is taken out and these are put in. *)
  If[! FreeQ[given, _Distributed], given = Flatten[(Hold /@ given) /. HoldPattern[Hold[And[p__]]] :> Hold[p]]];
  laws = Join @@ Cases[given, HoldPattern[Distributed[x_, law_]] :> ({#, Hold[law] //. List @@ defs, Hold[law]} & /@ If[MemberQ[{Alternatives, List}, Head[Unevaluated[x]]], {x}, {{x}}])];
  laws = Join @@ Replace[laws, {names_List, l__} :> ({#, l, names} & /@ Flatten[names //. Verbatim[Alternatives][a__] :> {a}]), {1}];
  lawSaid = Cases[given, HoldPattern[Distributed[x_, law_]] :> HoldForm[Distributed[x, law]]];
  (* A random unitary with E[f[U]] == E[f[U . V]] for every f and every unitary V has the Haar distribution, whatever the paper calls it.
     Averages over it are worked out exactly in checkMatrix, so that nothing more has to be known of it. *)
  haarNames = Module[{parts = Flatten[{List @@ ((Hold /@ given) /. HoldPattern[Hold[And[p__]]] :> Hold[p])}], unitary, asRandom, same},
    parts = Flatten[Function[h, List @@ (Hold /@ h)] /@ Flatten[parts]];
    unitary = Cases[parts, Hold[quodMatProp["unitary", x_]] | Hold[UnitaryMatrixQ[x_]] :> x, {1}];
    asRandom = Join[laws[[All, 1]], Join @@ Cases[parts, Hold[RandomQuantity[x__]] :> {x}, {1}]];
    same = Cases[parts, Hold[Expectation[f_[u_]] == Expectation[f_[Dot[x_, y_]]]] | Hold[Expectation[f_[Dot[x_, y_]]] == Expectation[f_[u_]]] /; Head[f] === symHead && ! NameQ["System`" <> ToString[f]] && MatchQ[Sort[{x, y}], Sort[{u, v_}] /; MemberQ[unitary, v] && ! MemberQ[asRandom, v] && FreeQ[{defs, steps}, v]] &&
      MemberQ[unitary, u] && MemberQ[asRandom, u] && FreeQ[{defs, steps}, f] :> {u, f}, {1}];
    given = Select[given, Function[Null, FreeQ[Hold[#], Expectation] || ! MatchQ[Hold[#], Hold[Expectation[f_[_]] == Expectation[f_[_]]] /; MemberQ[same[[All, 2]], f]], HoldAll]];
    DeleteDuplicates@Join[same[[All, 1]], Cases[laws, {x_, Hold[law_], __} /; MemberQ[unitary, x] && (Head[Unevaluated[law]] === CircularUnitaryMatrixDistribution || ! FreeQ[Hold[law], t_String /; StringContainsQ[t, "haar", IgnoreCase -> True]]) :> x]]];
  laws = DeleteCases[laws, {x_, __} /; MemberQ[haarNames, x]];
  given = DeleteCases[given, _Distributed];
  (* E[x] with a named distribution of numbers is worked out by Wolfram. *)
  laws = Function[{x, full, law, together}, {x, law, together,
    MatchQ[full, Hold[h_[___]] /; Head[h] === symHead && NameQ["System`" <> ToString[h]] && StringEndsQ[ToString[h], "Distribution"] &&
      ! StringContainsQ[ToString[h], "Multi" | "Matrix" | "Wishart" | "Dirichlet" | "Copula" | "Product"]] &&
      Length[together] == 1 && FreeQ[given, HoldPattern[Element[x | Verbatim[Alternatives][___, x, ___] | {___, x, ___}, _Matrices | _Vectors]]]}] @@@ laws;
  Do[given = Join[given, With[{x = one}, Hold[RandomQuantity[x]]]], {one, haarNames}];
  Do[given = Join[given, With[{x = one[[1]]}, Hold[RandomQuantity[x]]],
      If[one[[4]], With[{x = one[[1]]}, Replace[one[[2]], Hold[l_] :> Hold[lawRange[x, DistributionDomain[l]], DistributionParameterAssumptions[l]]]], Hold[]]], {one, laws}];
  lawRange[x_, Interval[{a_, b_}]] := And[Element[x, Reals], a === -Infinity || x >= a, b === Infinity || x <= b];
  lawRange[x_, Verbatim[Span][a_, b_]] := And[Element[x, Integers], a === -Infinity || x >= a, b === Infinity || x <= b];
  (* An average over randomness is written Expectation[x], with one argument. It stays inert under a head of the checker's own, which
     knows only that averages are linear, that independent quantities average separately, and what the assumptions say of them. *)
  {defs, given, steps} = {defs, given, steps} //. HoldPattern[Expectation[e_]] :> avgOf[e];
  (* O[x^3], O[1/n] and O[x - 1] as Wolfram writes them. *)
  {defs, given, steps} = {defs, given, steps} /. {HoldPattern[O[x_^k_Integer?Positive]] :> O[x]^k, HoldPattern[O[x_^k_Integer?Negative]] :> With[{m = -k}, O[x, Infinity]^m /; True], HoldPattern[O[x_ + c_?NumericQ]] :> With[{m = -c}, O[x, m] /; True]};
  (* A probability is the average of 1 where the event happens and 0 elsewhere. A variance or covariance is an average too, unless it is
     asked of a named distribution or a list of data. *)
  isEvent = Function[b, MemberQ[{Equal, Unequal, Less, LessEqual, Greater, GreaterEqual, Inequality, And, Or, Not, Element, NotElement, Xor, Implies}, Head[Unevaluated[b]]], HoldAll];
  ofRandom[e_] := ! ListQ[e] && StringFreeQ[ToString[Head[e]], "Distribution"];
  realNamed[e_] := With[{names = DeleteDuplicates@Cases[{e} /. avgOf[_] -> 0, x_ /; Head[Unevaluated[x]] === symHead && ! NumericQ[x], {0, Infinity}]},
    AllTrue[names, Function[x, MemberQ[Cases[laws, {n_, __, True} :> n], x] || ! FreeQ[given, HoldPattern[Element[x | Verbatim[Alternatives][___, x, ___], Reals | Integers | PositiveReals | NonNegativeReals | PositiveIntegers | NonNegativeIntegers]] |
      HoldPattern[(Less | LessEqual | Greater | GreaterEqual)[___, x, ___]]]]]];
  With[{own = Cases[defs, Verbatim[RuleDelayed][name_, _] :> name, {1}]},
    {defs, given, steps} = {defs, given, steps} //. Join[
      If[MemberQ[own, Probability], {}, {HoldPattern[Probability[Conditioned[a_, b_]]] :> avgOf[Boole[a && b]]/avgOf[Boole[b]], HoldPattern[Probability[a_]] :> avgOf[Boole[a]]}],
      (* Given an event, an average is taken over the outcomes in it. Given another random quantity it is itself random, and is left as it
         is: see quodOutcomes. *)
      {HoldPattern[avgOf[Conditioned[a_, b_]]] /; isEvent[b] :> avgOf[a Boole[b]]/avgOf[Boole[b]]},
      If[MemberQ[own, Variance], {}, {HoldPattern[Variance[Conditioned[a_, b_]]] :> avgOf[Conditioned[Abs[a - avgOf[Conditioned[a, b]]]^2, b]]}],
      If[MemberQ[own, StandardDeviation], {}, {HoldPattern[StandardDeviation[a_]] /; ofRandom[a] :> Sqrt[Variance[a]]}],
      If[MemberQ[own, Variance], {}, {HoldPattern[Variance[a_]] /; ofRandom[a] && realNamed[a] :> avgOf[a^2] - avgOf[a]^2,
        HoldPattern[Variance[a_]] /; ofRandom[a] :> avgOf[Abs[a - avgOf[a]]^2]}],
      If[MemberQ[own, Covariance], {}, {HoldPattern[Covariance[a_, b_]] /; ofRandom[a] && realNamed[{a, b}] :> avgOf[a b] - avgOf[a] avgOf[b],
        HoldPattern[Covariance[a_, b_]] /; ofRandom[a] :> avgOf[(a - avgOf[a]) Conjugate[b - avgOf[b]]]}]]];
  (* An average of what follows named distributions, alone or stated to be independent, is written out with them. The step as it
     was stays beside it, for what holds whatever the distribution is. *)
  plainSteps = steps;
  If[laws =!= {}, Module[{chance, mentions, put, usable, joint},
    chance = DeleteDuplicates@Flatten@Cases[given, (Independent | RandomQuantity)[a___] :> {a}, {0, Infinity}];
    mentions[h_] := Select[chance, ! FreeQ[h //. (avgOf[_] | HoldPattern[Expectation[_, _]]) -> 0 //. List @@ defs, #] &];
    usable = Select[laws, Last[#] && FreeQ[#[[2]] //. List @@ defs, Alternatives @@ chance] &];
    usable = Select[usable, Count[laws[[All, 1]], First[#]] == 1 &];
    joint[xs_] := Length[xs] == 1 || ! FreeQ[given, _Independent?(Function[i, SubsetQ[List @@ i, xs]])];
    put[h : Hold[e_]] := With[{xs = mentions[h]}, Which[
      xs =!= {} && SubsetQ[usable[[All, 1]], xs] && joint[xs],
        Replace[Join[h, Join @@ (Function[x, Replace[SelectFirst[usable, First[#] === x &][[2]], Hold[l_] :> Hold[Distributed[x, l]]]] /@ xs)],
          {Hold[a_, one_] :> Hold[Expectation[a, one]], Hold[a_, more__] :> Hold[Expectation[a, {more}]]}],
      Length[xs] > 1 && MatchQ[h, Hold[_Plus]],
        Replace[Join @@ (put /@ Replace[h, Hold[Plus[a__]] :> List @@ (Hold /@ Hold[a])]), Hold[a__] :> Hold[Plus[a]]],
      True, Hold[avgOf[e]]]];
    {given, steps} = Replace[{given, steps}, HoldPattern[avgOf[e_]] :> With[{new = put[Hold[e] //. inPlace[Hold[a_]] :> a]}, inPlace[new] /; True], {0, Infinity}] //.
      inPlace[Hold[e_]] :> e]];
  avgHeads = avgOf | Independent | RandomQuantity;
  (* Asked about a matrix that is only a name, Wolfram answers for the name: Dimensions[A] is {}, MatrixQ[A] is False, and And @@ takes
     the parts of whatever stands there, even of Table[c[i] > 0, {i, n}]. Each would make a true assumption false. So these wait
     until there is a list to ask about. *)
  patientHeads = Length | Dimensions | ArrayDepth | ListQ | VectorQ | MatrixQ | SquareMatrixQ | ArrayQ | AllTrue | AnyTrue | NoneTrue | MemberQ | Flatten;
  {defs, given, steps, plainSteps} = {defs, given, steps, plainSteps} //. {(h : patientHeads)[x_, more___] :> patient[h][x, more], HoldPattern[Apply[f_, x_]] :> applied[f][x], HoldPattern[Map[f_, x_]] :> mapped[f][x]};
  patient[h_][x_List, more___] := h[x, more];
  applied[f_][x_List] := f @@ x;
  mapped[f_][x_List] := f /@ x;
  applied[And][x : True | False] := x;
  (* A comparison of two vectors, threaded, holds for every entry. *)
  applied[And][(rel : Equal | Less | LessEqual | Greater | GreaterEqual)[a_, b_]] /; ListQ[a] || ListQ[b] := partwise[rel, a, b];
  partwise[rel_, a_, b_] := Which[
    ListQ[a] && ListQ[b], If[Length[a] === Length[b], And @@ MapThread[partwise[rel, #1, #2] &, {a, b}], $Failed],
    ListQ[a], And @@ (partwise[rel, #, b] & /@ a),
    ListQ[b], And @@ (partwise[rel, a, #] & /@ b),
    True, rel[a, b]];
  (* A size that nothing states is a symbol of the checker's own: it is written as a letter the selection doesn't use. *)
  dimsNamed[e_] := Module[{sizes, free},
    sizes = Select[madeSizes, ! FreeQ[{e}, #] &];
    If[sizes === {}, Return[e, Module]];
    free = Select[quodLetters[], FreeQ[{defsIn, givenIn, stepsIn}, #] &];
    e /. Thread[Take[sizes, UpTo[Length[free]]] -> Take[free, UpTo[Length[sizes]]]]];
  named[e_] := dimsNamed[If[Head[e] === HoldForm, e /. HoldPattern[rateOf[x_, v_]] :> D[x, v], e /. rateOf -> "D"] /. {givenThat[f_, 1][a_, b_, y___] :> f[a | b, y], givenThat[f_, 2][x_, a_, b_, y___] :> f[x, a | b, y], givenThat[f_, 3][w_, x_, a_, b_, y___] :> f[w, x, a | b, y], givenThat[f_, _] :> f} /. avgOf[Boole[x_]] :> "Probability"[x] /. laterNames /. matPredBack /. avgOf -> "Expectation" /. {patient[h_] :> With[{name = SymbolName[h]}, name /; True], applied[f_][x_] :> "Apply"[f, x], mapped[f_][x_] :> "Map"[f, x]}] //. (atoms /. {(a_ -> b_) :> (b -> a), (Verbatim[RuleDelayed][Subscript[base_, __], fresh_[__]]) :> (fresh[l__] :> Subscript[base, l])});
  tex[h_] := Quiet@Check[StringTake[ToString[TeXForm[named[h /. HoldPattern[applied[And][Thread[x_]]] :> x /. applied[And][x : _Equal | _Less | _LessEqual | _Greater | _GreaterEqual] :> x] /. KroneckerProduct -> CircleTimes]], UpTo[6000]], ""];
  text[e_] := StringTake[StringReplace[ToString[named[e] /. {areaOf -> "Integrate", sumOf -> "Sum", productOf -> "Product"}, InputForm],
      {"\"Integrate\"[" -> "Integrate[", "\"Sum\"[" -> "Sum[", "\"Product\"[" -> "Product[", "\"Expectation\"[" -> "Expectation[", "\"Apply\"[" -> "Apply[", "\"D\"[" -> "D[", "\"Probability\"[" -> "Probability[", "\"Map\"[" -> "Map[",
       "\"" ~~ h : (SymbolName /@ patientHeads) ~~ "\"[" :> h <> "["}], UpTo[3000]];
  (* A matrix that depends on time, such as \[Rho][t], is a matrix name of its own at each argument, and so is its derivative, which has
     the same shape and, where \[Rho][t] is Hermitian, symmetric or diagonal for all t, that property too. Wolfram's D takes a matrix for a
     number, so the rules for products, traces, inverses and exponentials are given here. *)
  trackMatrices[] := Module[{lists, declared, functions, apps, names, facts, order, vars, matty, extra = {}, found, orders, solve},
    lists = Cases[given, HoldPattern[Element[lhs_, spec : _Matrices | _Vectors]] :> ({#, spec} & /@ If[MemberQ[{Alternatives, List}, Head[lhs]], List @@ lhs, {lhs}]), {0, Infinity}];
    declared = Join @@ lists;
    If[declared === {} || FreeQ[{defs, given, steps}, D | Derivative], Return[Null, Module]];
    names = Join[Cases[atoms, Verbatim[RuleDelayed][_, fresh_[__]] :> fresh], Cases[defs, Verbatim[RuleDelayed][name_, _] :> name, {1}]];
    functions = DeleteDuplicatesBy[Select[declared, Function[entry, With[{e = First[entry]},
      ! AtomQ[e] && Head[Head[e]] === symHead && ! MemberQ[names, Head[e]] && ! MemberQ[{List, Alternatives}, Head[e]]]]], Head[First[#]] &];
    vars = DeleteDuplicates@Cases[{defs, given, steps}, HoldPattern[D[_, v_ | {v_, _}]] :> v, {0, Infinity}];
    order = Min[3, Total[Cases[{defs, given, steps}, HoldPattern[D[_, v_]] :> If[MatchQ[v, {_, _Integer}], Last[v], 1], {0, Infinity}]] +
      Total[Cases[{defs, given, steps}, Derivative[k__] :> Plus[k], {0, Infinity}, Heads -> True]]];
    Do[With[{head = Head[First[f]], spec = f[[2]], declaredAt = First[f]},
        apps = DeleteDuplicates@Cases[{defs, given, steps} /. Derivative[__][_][___] :> 1, a_ /; Head[a] === head, {0, Infinity}];
        apps = DeleteDuplicates@Join[apps, Cases[{defs, given, steps}, Derivative[__][head][args___] :> head[args], {0, Infinity}]];
        facts = DeleteDuplicates@Cases[given, quodMatProp[kind_, declaredAt] :> kind, {0, Infinity}];
        Do[
          names = Table[Module[{matrix}, matrix], {order + 1}];
          AppendTo[laterNames, First[names] -> app];
          If[app =!= declaredAt, With[{nm = First[names]}, extra = Join[extra, {Hold[Element[nm, spec]]}, Function[kind, Hold[quodMatProp[kind, nm]]] /@ facts]]];
          Do[If[MemberQ[List @@ app, v],
              If[Count[app, v, {0, Infinity}] == 1,
                Do[rateTable[{names[[j]], v}] = names[[j + 1]];
                  With[{nm = names[[j + 1]], at = First@FirstPosition[List @@ app, v], many = Length[app]},
                    AppendTo[laterNames, nm -> Derivative[Sequence @@ ReplacePart[ConstantArray[0, many], at -> j]][head] @@ app];
                    extra = Join[extra, {Hold[Element[nm, spec]]}, Function[kind, Hold[quodMatProp[kind, nm]]] /@ Intersection[facts, {"hermitian", "antihermitian", "symmetric", "antisymmetric", "diagonal"}]]],
                  {j, order}],
                rateTable[{First[names], v}] = $Failed]; Break[],
              If[! FreeQ[app, v], rateTable[{First[names], v}] = $Failed]],
            {v, vars}],
          {app, apps}]],
      {f, functions}];
    {defs, given, steps, plainSteps} = {defs, given, steps, plainSteps} /. (Reverse /@ laterNames);
    matrixNames = DeleteDuplicates@Join[Select[declared[[All, 1]], AtomQ[#] || ! MemberQ[functions[[All, 1]], #] &], laterNames[[All, 1]]];
    matty = FixedPoint[Function[known, DeleteDuplicates@Join[known, Cases[defs, Verbatim[RuleDelayed][name_, value_] /; ! FreeQ[Hold[value], Alternatives @@ known] :> name, {1}]]], matrixNames, 8];
    {defs, given, steps, plainSteps} = {defs, given, steps, plainSteps} //. {
      HoldPattern[D[e_, v_, w__]] /; ! FreeQ[Hold[e], Alternatives @@ matty] :> D[D[e, v], w],
      HoldPattern[D[e_, {v_, k_Integer}]] /; ! FreeQ[Hold[e], Alternatives @@ matty] && k == 1 :> rateOf[e, v],
      HoldPattern[D[e_, {v_, 2}]] /; ! FreeQ[Hold[e], Alternatives @@ matty] :> rateOf[rateOf[e, v], v],
      HoldPattern[D[e_, {v_, 3}]] /; ! FreeQ[Hold[e], Alternatives @@ matty] :> rateOf[rateOf[rateOf[e, v], v], v],
      HoldPattern[D[e_, v_]] /; Head[v] =!= List && ! FreeQ[Hold[e], Alternatives @@ matty] && ! MemberQ[matty, v] :> rateOf[e, v]};
    {defs, given, steps, plainSteps} = {defs, given, steps, plainSteps} //. HoldPattern[rateOf[m_, v_]] /; AtomQ[Unevaluated[m]] && ! MatchQ[Lookup[rateTable, Key[{m, v}], $Failed], $Failed] :> With[{r = rateTable[{m, v}]}, r /; True];
    given = Join[given, Join @@ extra /. {} -> Hold[]];
    (* An equation of motion, however it is arranged, gives the derivative. *)
    found = Complement[laterNames[[All, 1]], Cases[laterNames, (nm_ -> app_) /; FreeQ[app, Derivative] :> nm]];
    solve[a_, b_] := Module[{e = Expand[a - b], c, rest, one},
      one = SelectFirst[Reverse[Select[found, ! FreeQ[e, #] &]], (c = Coefficient[e, #]; rest = Expand[e - c #]; c =!= 0 && FreeQ[c, Alternatives @@ matrixNames] && FreeQ[rest, #]) &, None];
      If[one === None, None, {one, Expand[-rest/c]}]];
    given = given /. HoldPattern[Equal[a_, b_]] /; ! FreeQ[Hold[a, b], Alternatives @@ found] && ! MemberQ[found, Unevaluated[a]] :>
      With[{got = Quiet[solve[a, b]]}, With[{x = got[[1]], y = got[[2]]}, (x == y) /; True] /; got =!= None]];
  (* The derivative of what has matrices in it. What no rule covers stays as it is, and is then neither proved nor tested. *)
  rateOf[e_, v_] := Module[{free, rate, out, scalarish, product},
    free = FreeQ[#, Alternatives @@ matrixNames] &;
    scalarish[x_] := free[x] || MemberQ[{Tr, Det}, Head[x]] || MemberQ[{Plus, Times, Power, Log, Exp, Sin, Cos, Sinh, Cosh, Tanh, Sqrt, Abs}, Head[x]] && AllTrue[List @@ x, scalarish];
    rate[x_] := rateOf[x, v];
    product[h_, x_] := Total@DeleteCases[Table[With[{r = rate[x[[i]]]}, If[r === 0, 0, ReplacePart[x, i -> r]]], {i, Length[x]}], 0];
    out = Which[
      free[e], D[e, v],
      MemberQ[matrixNames, e], With[{r = Lookup[rateTable, Key[{e, v}], 0]}, If[ListQ[rules], Nest[# /. rules &, r, Length[rules]], r]],
      Head[e] === Plus, rate /@ e,
      Head[e] === Times || Head[e] === Dot || Head[e] === KroneckerProduct, product[Head[e], e],
      MatchQ[e, Tr[MatrixPower[_, _]]] && ! IntegerQ[e[[1, 2]]] && FreeQ[e[[1, 2]], v],
        With[{x = e[[1, 1]], k = e[[1, 2]]}, With[{r = rate[x]}, If[r === 0, 0, k Tr[MatrixPower[x, k - 1] . r]]]],
      MatchQ[e, Tr[MatrixExp[_]]], With[{x = e[[1, 1]]}, With[{r = rate[x]}, If[r === 0, 0, Tr[r . MatrixExp[x]]]]],
      MemberQ[{Tr, Transpose, ConjugateTranspose, avgOf}, Head[e]] && Length[e] == 1, With[{r = rate[First[e]]}, If[r === 0, 0, Head[e][r]]],
      Head[e] === Inverse, With[{r = rate[First[e]]}, If[r === 0, 0, -(e . r . e)]],
      Head[e] === Det, With[{r = rate[First[e]]}, If[r === 0, 0, e Tr[Inverse[First[e]] . r]]],
      MatchQ[e, MatrixPower[_, _Integer]],
        With[{x = First[e], k = Last[e]}, With[{r = rate[x]}, Which[r === 0 || k === 0, 0,
          k > 0, Sum[Dot @@ Join[ConstantArray[x, i], {r}, ConstantArray[x, k - 1 - i]], {i, 0, k - 1}],
          True, With[{y = Inverse[x]}, Sum[Dot @@ Join[ConstantArray[y, i], {-(y . r . y)}, ConstantArray[y, -k - 1 - i]], {i, 0, -k - 1}]]]]] /. Dot[one_] :> one,
      (* e^(s A) with a fixed matrix A: the derivative of s times A in front. *)
      Head[e] === MatrixExp,
        With[{x = First[e]}, With[{number = If[Head[x] === Times, Select[x, free], 1], matrix = If[Head[x] === Times, Select[x, ! free[#] &], x]},
          Which[rate[x] === 0, 0, FreeQ[matrix, v] && rate[matrix] === 0, D[number, v] matrix . e, True, $Failed]]],
      ! MemberQ[{Tr, Det}, Head[e]] && AllTrue[List @@ e, scalarish],
        With[{marks = Table[Module[{mark}, mark], {Length[e]}]},
          Sum[With[{r = rate[e[[i]]]}, If[r === 0, 0, r (D[Head[e] @@ marks, marks[[i]]] /. Thread[marks -> List @@ e])]], {i, Length[e]}]],
      True, $Failed];
    out /; FreeQ[out, $Failed]];
  trackMatrices[];
  (* Asked of the parts of held expressions, where looking at an integral must not work it out. *)
  isIndexed = Function[e, MemberQ[indexedHeads, Head[Unevaluated[e]]], HoldAll];
  indexedHeads = Cases[atoms, Verbatim[RuleDelayed][_, fresh_[__]] :> fresh];
  (* Decimals become the exact numbers they are written as, so rounding can't hide or fake a difference. *)
  (* What is asked for numerically is read as its exact form too: worked out at once, it would be rounded to 16 digits. *)
  exact[h_] := (h //. {
      HoldPattern[NIntegrate[body_, ranges__List, ___Rule]] :> Integrate[body, ranges],
      HoldPattern[NSum[body_, ranges__List, ___Rule]] :> Sum[body, ranges],
      HoldPattern[NProduct[body_, ranges__List, ___Rule]] :> Product[body, ranges]}) /. r_Real :> With[{q = Rationalize[r, 0]}, q /; True];
  isName[s_] := (Head[s] === symHead || isIndexed[s]) && ! NumericQ[s];
  (* f(x) = f says nothing, and would only run in a circle. *)
  rules = DeleteCases[List @@ exact[defs], Verbatim[RuleDelayed][f_, f_ | Verbatim[Function][_, f_]]];
  (* An assumption "name == value" fixes the name, so it is replaced as a definition is. *)
  eqRules = Cases[exact[given], HoldPattern[Equal[s_, e_]] /; isName[s] && FreeQ[Hold[e], s] && FreeQ[rules[[All, 1]], s] :> (s :> e), {1}];
  (* "x[t] == A Cos[w t] + B Sin[w t]", said of every t, says which function x is. It is used so where the step takes a derivative of x
     or integrates it by that t: a value put in for x[t] alone would leave nothing to differentiate. *)
  Do[With[{f = Head[one[[1]]], args = List @@ one[[1]], value = one[[2]]},
      If[Head[f] === symHead && ! NameQ["System`" <> ToString[f]] && AllTrue[args, Head[#] === symHead &] && DuplicateFreeQ[args] && AllTrue[args, ! FreeQ[value, #] &] && FreeQ[value, f] &&
          ! MemberQ[args, value] && FreeQ[Join[rules, eqRules][[All, 1]], f] && Count[exact[given], HoldPattern[Equal[f[___], _]] | HoldPattern[Equal[_, f[___]]]] == 1 && FreeQ[exact[given], Derivative[__][f]] &&
          (! FreeQ[steps, Derivative[__][f]] || ! FreeQ[steps, HoldPattern[(D | Integrate)[b_, v_ | {v_, ___}, ___]] /; ! FreeQ[Hold[b], f] && MemberQ[args, Unevaluated[v]]]),
        AppendTo[eqRules, With[{g = Function[Evaluate[args], Evaluate[value]]}, f :> g]]]],
    {one, Cases[exact[given], HoldPattern[Equal[c : _[__], e_]] :> {c, e}, {1}]}];
  eqRules = DeleteDuplicatesBy[eqRules, First];
  rules = Join[rules, eqRules];
  substitute[h_] := Nest[# /. rules &, h, Length[rules]];
  circular = rules =!= {} && AnyTrue[rules[[All, 1]], ! FreeQ[substitute[Hold @@ {#}], #] &];
  domainNames = {True, False, None, Null, Infinity, Indeterminate, Reals, Integers, Rationals, Complexes, Algebraics, Primes, Booleans,
    PositiveReals, NegativeReals, NonNegativeReals, NonPositiveReals, PositiveIntegers, NegativeIntegers, NonNegativeIntegers,
    NonPositiveIntegers, PositiveRationals, NegativeRationals, NonNegativeRationals, NonPositiveRationals,
    Matrices, Vectors, Symmetric, Antisymmetric, Hermitian, Commutator, Anticommutator, InvertibleMatrixQ};
  varsOf[expr_] := Join[
    (* x[i] under a sum over i is no single quantity. *)
    DeleteDuplicates@Cases[{expr}, e_ /; isIndexed[e] && FreeQ[Unevaluated[e], Alternatives @@ hidden], {0, Infinity}],
    DeleteDuplicates@Cases[{expr} /. e_ /; isIndexed[e] :> 1,
      s_ /; Head[Unevaluated[s]] === symHead && ! NumericQ[s] && ! MemberQ[domainNames, s] && ! MemberQ[hidden, s], {0, Infinity}]];
  (* An assumption about a sum with a condition that Wolfram would not use says something else than is meant. *)
  lostParts = If[circular, {}, With[{put = substitute[exact[given]]}, Select[Table[Extract[put, {i}, Hold], {i, Length[put]}], quodLeftOut[#] =!= {} &]]];
  assumParts = If[circular, {}, DeleteCases[List @@ DeleteCases[substitute[exact[given]], x_ /; MemberQ[lostParts, Hold[x]]], True]];
  assumParts = Flatten[If[Head[#] === And, List @@ #, {#}] & /@ assumParts];
  (* What is said of averages and of what is random goes only to the steps that have an average in them. *)
  avgParts = Select[assumParts, ! FreeQ[#, avgHeads] &];
  If[laws =!= {}, given = DeleteCases[given, _RandomQuantity | _Independent]];
  assumParts = Select[assumParts, FreeQ[#, avgHeads] &];
  (* RandomQuantity[x, q[x]] says that x is random with the density q. *)
  densities = DeleteDuplicates@Cases[avgParts, HoldPattern[RandomQuantity[v_, q_]] /; ! isName[q] && ! FreeQ[q, First[Flatten[{v}]]] :> {Flatten[{v}], q}, {0, Infinity}];
  avgParts = avgParts /. HoldPattern[RandomQuantity[v_, q_]] /; ! isName[q] && ! FreeQ[q, First[Flatten[{v}]]] :> RandomQuantity[v];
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
  isMatOrOpAssumQ[p_] := ! FreeQ[p, Alternatives @@ matrixHeadsAll] || ! FreeQ[p, patient | applied | mapped] ||
    MatchQ[p, HoldPattern[Element[_, _Matrices | _Vectors]]];
  (* A sum looks at the assumptions in force as it is worked out, so one among them would call itself without end. *)
  sumParts = Select[assumParts, ! isMatOrOpAssumQ[#] && ! FreeQ[#, _Sum | _Product] &];
  assumParts = Select[assumParts, isMatOrOpAssumQ[#] || FreeQ[#, _Sum | _Product] &];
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
  (* Quod stops a script at 90 seconds, so everything here ends before that. Two checks in one script share the time. *)
  stopAt = AbsoluteTime[] + timeShare;
  within = Function[{work, seconds, otherwise}, TimeConstrained[work, Max[0.05, Min[seconds, stopAt - AbsoluteTime[]]], otherwise], HoldAll];
  (* quodParts for the quantities "own" of a step. A sum, an integral or the value of an unknown function counts as one more quantity.
     Worked out once for steps with the same quantities. *)
  partsOf[conds_List, own_List, whole_List, free_List, sizes_List, few_] := Module[{key = {conds, Sort[own], few}, calls, stand, plain, vars},
    If[! KeyExistsQ[partsKnown, key],
      calls = DeleteDuplicates@Cases[conds, e_ /; MatchQ[e, _Sum | _Product | _Integrate | _Limit | _FourierTransform | _LaplaceTransform] || unknownQ[e], {0, Infinity}];
      stand = Table[Module[{value}, value], {Length[calls]}];
      plain = conds /. Thread[calls -> stand];
      vars = DeleteDuplicates@Join[own, varsOf[plain]];
      partsKnown[key] = Replace[within[quodParts[plain, vars, own, whole, free, sizes, few, 5], 8, <|"points" -> {}, "far" -> {}, "turned" -> {}, "all" -> False|>],
        found_Association :> MapAt[Function[points, DeleteCases[#, (Alternatives @@ stand -> _)] & /@ points], found, {{"points"}, {"far"}, {"turned"}}]]];
    partsKnown[key]];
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
    values = DeleteDuplicates@Cases[parts, _Sum | _Product | _?unknownQ, {0, Infinity}];
    names = Table[Module[{value}, value], {Length[values]}];
    plain[e_] := e /. Thread[values -> names];
    links = If[Head[values[[#1]]] === Head[values[[#2]]] && Length[values[[#1]]] === Length[values[[#2]]],
        Or @@ Append[MapThread[Unequal, {plain[List @@ values[[#1]]], plain[List @@ values[[#2]]]}], names[[#1]] == names[[#2]]],
        True] & @@@ Subsets[Range[Length[values]], {2}];
    all = And @@ Join[plain[parts], links];
    Which[all === True, "fine", all === False, "clash", True,
      vs = varsOf[all];
      found = If[vs === {}, None, Quiet[FindInstance[all, vs]]];
      (* Two sums over one function are not free of each other, so values for them show only that no clash was seen. *)
      Which[found === {}, "clash", ! MatchQ[found, {{__Rule}}], "unknown",
        Module[{sums = Select[values, MatchQ[#, _Sum | _Product] &], heads},
          heads = DeleteDuplicates[Head /@ Cases[sums, _?unknownQ, {0, Infinity}]];
          sums === {} || Length[sums] == 1 && FreeQ[parts /. First[sums] -> 1, Alternatives @@ heads]], "fine", True, "unknown"]]];
  assumState = Which[
    circular || assumParts === {} && sumParts === {}, "fine",
    checkMatAssumClash[matAssumParts], "clash",
    scalarAssumParts === {} && sumParts === {}, "fine",
    True, within[holdTogether[Join[scalarAssumParts, sumParts]], 2, "unknown"]];
  If[assumState === "unknown" && TrueQ[within[AnyTrue[Subsets[Join[scalarAssumParts, sumParts], {1, 3}], holdTogether[#] === "clash" &], 3, False]], assumState = "clash"];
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
      sumOf -> (If[FreeQ[{##}, DirectedInfinity], Sum[##], If[quodGrows[##], Indeterminate, Check[NSum[##, WorkingPrecision -> 40], Indeterminate]]] &),
      productOf -> (If[FreeQ[{##}, DirectedInfinity], Product[##], Check[NProduct[##, WorkingPrecision -> 40], Indeterminate]] &)}, 30];
  (* What a side is made of before its terms cancel, which is what numerical integrals and sums are off by a little of. *)
  sizeOf[e_List, rules_] := Max[sizeOf[#, rules] & /@ e];
  sizeOf[e_Plus, rules_] := Total[sizeOf[#, rules] & /@ List @@ e];
  sizeOf[e_Times, rules_] := Times @@ (sizeOf[#, rules] & /@ List @@ e);
  sizeOf[e_, rules_] := Abs[atPoint[e, rules]];

  (* What the equations give for a name. Whatever else they leave unknown is solved along with it: as many further unknowns as
     there are further equations, taken from what the formula doesn't mention. Of the ways to do that, the one whose answer is
     closest to being written in the formula's own symbols is taken. None when the name can't be had. *)
  solveFor[name_, equations_, formula_, running_] := Module[{transforms, stand, system, others, free, count, choices, best = None, score, got, value, partial, onlyOne},
    transforms = DeleteDuplicates@Cases[equations, _FourierTransform | _LaplaceTransform, {0, Infinity}];
    stand = Table[Module[{image}, image], {Length[transforms]}];
    system = equations /. Thread[transforms -> stand];
    If[FreeQ[system, name], Return[None, Module]];
    free = varsOf[formula];
    others = Complement[varsOf[system], free, {name}, running, stand];
    count = Max[0, Min[Length[system] - 1 - Length[stand], Length[others]]];
    choices = Join[#, stand] & /@ Join @@ Table[Subsets[others, {n}], {n, count, 0, -1}];
    (* Through an inverse function, Solve gives one value and leaves out any others. It is the only one where what is left of the
       equations, once the further unknowns are put in, always rises or always falls with the name over its stated range. *)
    onlyOne[choice_] := Module[{left = system, at, mine = Select[assumParts, ! FreeQ[#, name] &]},
      Do[at = SelectFirst[left, MatchQ[#, u == e_ /; FreeQ[e, u]] &, None];
        If[at =!= None, left = DeleteCases[left, at] /. u -> Last[at]], {u, choice}];
      Length[left] === 1 && MatchQ[First[left], _ == _] && mine =!= {} &&
        AllTrue[mine, MatchQ[#, Element[name, Reals] | (Greater | GreaterEqual | Less | LessEqual)[name, b_ /; FreeQ[b, name]]] &] &&
        With[{slope = D[Subtract @@ First[left], name], known = And @@ Append[assumParts, Element[name, Reals]]},
          AnyTrue[{slope > 0, slope < 0}, TrueQ[Quiet@within[FullSimplify[#, known], 2, False]] &]]];
    Do[
      If[AbsoluteTime[] > stopAt || (best =!= None && First[First[best]] === 0), Break[]];
      partial = False; got = $Aborted;
      Quiet@within[Check[got = Solve[system, Join[{name}, choice]], partial = True, {Solve::ifun}], 6, $Aborted];
      If[MatchQ[got, {{__Rule}}],
        value = name /. First[got];
        If[value =!= name && Head[value] =!= ConditionalExpression && FreeQ[value, Alternatives @@ Append[choice, name]] &&
            (! partial || onlyOne[choice]),
          score = {Length[Complement[varsOf[value], free]], Count[choice, s_ /; ! FreeQ[assumParts, s]]};
          If[best === None || Order[score, First[best]] === 1, best = {score, value, choice, First[got]}]]],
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
    (* What is said of a sum can't be in force while sums are worked out. Leaving it out can only lose a proof, not give one. *)
    If[! FreeQ[premise, _Sum | _Product],
      If[asks === Resolve, Return[None, Module]];
      premise = Join[Hold[], Sequence @@ Select[Table[Extract[premise, {i}, Hold], {i, Length[premise]}], FreeQ[#, _Sum | _Product] &]]];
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
        ok > 0 && partsOf[scalarAssumParts, Intersection[sVars, varsOf[ncRaw]], {}, {}, {37}, True] === None, plainAnswer["NUMERIC_OK", <|"points" -> ok, "domainKind" -> "operators", "only" -> ""|>],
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
     scalarVars, scalarOKQ, drawScalar, allReal = False, fieldless, unsaid, loose, drawnReal = {}, drawnPositive = {}, looseReal = False, pieces, runAll,
     dimClasses, dimBase = {}, dimTable, linkedSizes, satisfied, holdsAt, sameValue, unread, drawFixed, spaceOf, haarDegree, haarGroup, haarValues, adjust,
     hasAvg = ! FreeQ[full, avgOf], random = {}, apartBy = {}, findRandom, noRandom = False, scalarLike, spread, settle, settled, meanOf, meanRules,
     separate, avgProof, avgModel, averaged, randomIn, pinned = {}, flat = False, possible,
     p, s, v, e, arg, i, j, k, n},
    addProp[s_, p_] := (matProps[s] = DeleteDuplicates@Append[Lookup[matProps, s, {}], p]);
    addField[s_, f_] := If[! KeyExistsQ[matField, s] || matField[s] === "untyped", matField[s] = f];
    findRoot[x_] := Module[{r = x}, While[KeyExistsQ[dsuParent, r] && dsuParent[r] =!= r, r = dsuParent[r]]; r];
    unify[a_, b_] := Module[{ra = findRoot[a], rb = findRoot[b]},
      If[ra === rb, Return[True, Module]];
      If[IntegerQ[ra] && IntegerQ[rb], Return[False, Module]];
      (* A length given as a letter is never taken to be 1, or much that is false of longer vectors would pass. *)
      If[ra === 1 || rb === 1, Return[False, Module]];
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
    (* Wolfram makes Vectors[n] into Vectors[n, Complexes] by itself, so whether a field is stated is read off the words. *)
    fieldless = Flatten[Cases[{given, start}, HoldPattern[Element[names_, Vectors[_] | Matrices[_]]] :> (names /. Alternatives -> List), {0, Infinity}]];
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
                  addField[s, If[MemberQ[fieldless, s], "untyped", fld]];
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
                  addField[s, If[MemberQ[fieldless, s], "untyped", fld]],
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
                    Which[
                      (* A number, as from x . y, times what follows. *)
                      findRoot /@ cur === {1, 1} && findRoot[nxt[[1]]] =!= 1, cur = nxt,
                      (* A vector on the left stands as a row, as in x . y and x . A, and what comes out is a vector again. *)
                      findRoot[cur[[2]]] === 1 && findRoot[cur[[1]]] =!= 1 && findRoot[nxt[[1]]] =!= 1,
                        If[! unify[cur[[1]], nxt[[1]]], shapeOk = False];
                        cur = {nxt[[2]], cur[[2]]},
                      True,
                        If[! unify[cur[[2]], nxt[[1]]], shapeOk = False];
                        cur = {cur[[1]], nxt[[2]]}],
                  True, cur = {}],
                {arg, Rest[List @@ e]}];
              cur],
          Head[e] === Plus,
            Module[{cur = {}, shapes = exprShape /@ List @@ e, outer},
              (* The KroneckerProduct of two vectors added to a matrix is their outer product, as Wolfram has it. *)
              If[AnyTrue[shapes, Length[#] == 2 && findRoot[#[[2]]] =!= 1 &],
                outer[HoldPattern[KroneckerProduct[a_, b_]]] := With[{x = exprShape[a], y = exprShape[b]},
                  If[AllTrue[{x, y}, Length[#] == 2 && findRoot[#[[2]]] === 1 && findRoot[#[[1]]] =!= 1 &], {x[[1]], y[[1]]}, None]];
                outer[HoldPattern[Times[___, k_KroneckerProduct, ___]]] := outer[k];
                outer[_] := None;
                shapes = MapThread[Replace[outer[#1], None -> #2] &, {List @@ e, shapes}]];
              Do[
                Which[
                  nxt === {}, Null,
                  cur === {}, cur = nxt,
                  Length[cur] == 2 && Length[nxt] == 2,
                    If[! unify[cur[[1]], nxt[[1]]] || ! unify[cur[[2]], nxt[[2]]], shapeOk = False],
                  True, Null],
                {nxt, shapes}];
              cur],
          Head[e] === Times,
            Module[{cur = {}, nxt},
              Do[
                nxt = exprShape[arg];
                If[Length[nxt] == 2 && (cur === {} || findRoot /@ nxt =!= {1, 1}), cur = nxt],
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
        Return[proved[], Module]];
      (* Written out as sums of words, where a trace doesn't care with which factor it begins. *)
      With[{words = Quiet@within[FixedPoint[Function[x, Expand[spread[x //. {
            MatrixPower[b_, k_Integer] /; 1 < k <= 6 :> Dot @@ ConstantArray[b, k],
            HoldPattern[(h : Transpose | ConjugateTranspose)[Dot[w__]]] :> Dot @@ (h /@ Reverse[{w}])}] /.
              HoldPattern[Tr[u : Dot[_, __]]] :> Tr[First[Sort[NestList[RotateLeft, u, Length[u] - 1]]]]]], lhsNorm - rhsNorm, 8], 3, $Aborted]},
        If[words === 0 || words =!= $Aborted && scalarLike[words] && TrueQ[Quiet@within[Simplify[words == 0, scalarAssum], 2, False]], Return[proved[], Module]]]];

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
        ! isReal && MemberQ[drawnPositive, v], RandomReal[{0.4, 2.5}],
        isReal || allReal || MemberQ[drawnReal, v], RandomReal[{0.4, 2.5}] * RandomChoice[{-1, 1}],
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
      If[IntersectingQ[random, haarNames], Return[haarValues[base], Module]];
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
    (* The Haar average of a polynomial in the entries of U and of their conjugates is that over a finite group of unitaries: the products
       of shifts and phases where each has degree 1, and the Clifford group for sizes 2 and 3 up to degree 2. The factors 1, I, -1 and -I
       make what has more of the one than of the other average to zero, as it should. *)
    haarDegree[e_, u_] := Which[
      e === u, {1, 0}, FreeQ[e, u], {0, 0},
      MatchQ[e, _ConjugateTranspose | _Conjugate | Inverse[u]], Reverse[haarDegree[First[e], u]],
      MatchQ[e, _Transpose | _Tr], haarDegree[First[e], u],
      MatchQ[e, _Plus], MapThread[Max, haarDegree[#, u] & /@ List @@ e],
      MatchQ[e, _Dot | _Times | _KroneckerProduct], Total[haarDegree[#, u] & /@ List @@ e],
      MatchQ[e, Power[_Abs, _Integer?(EvenQ[#] && # > 0 &)]], With[{both = Total[haarDegree[First[First[e]], u]]}, Last[e]/2 {both, both}],
      MatchQ[e, (Power | MatrixPower)[_, _Integer?Positive]], Last[e] haarDegree[First[e], u],
      True, {Infinity, Infinity}];
    haarGroup[d_, degree_] := haarGroup[d, degree] = Module[{shift = RotateRight[IdentityMatrix[d]], phase = DiagonalMatrix[Exp[2. Pi I Range[0, d - 1]/d]], gens, plain, all, new, key},
      If[degree > 2 || degree == 2 && d > 3, Return[None, Module]];
      If[degree <= 1, all = Flatten[Table[MatrixPower[shift, a] . MatrixPower[phase, b], {a, 0, d - 1}, {b, 0, d - 1}], 1],
        (* Two unitaries that differ by a phase count as one. *)
        key[m_] := With[{first = SelectFirst[Flatten[m], Abs[#] > 10^-6 &]}, Round[m Abs[first]/first, 10^-5] /. x_?NumericQ :> Round[1000 x]];
        gens = {Table[Exp[2. Pi I j k/d], {j, 0, d - 1}, {k, 0, d - 1}]/Sqrt[N[d]], DiagonalMatrix[If[d == 2, {1., I}, Table[Exp[2. Pi I j (j - 1)/2/d], {j, 0, d - 1}]]], N[shift], phase};
        all = {N[IdentityMatrix[d]]}; new = all;
        While[new =!= {} && Length[all] < 400,
          plain = DeleteDuplicatesBy[Join @@ Table[m . g, {m, new}, {g, gens}], key];
          new = Select[plain, Function[m, ! MemberQ[key /@ all, key[m]]]]; all = Join[all, new]];
        If[Length[all] =!= If[d == 2, 24, 216], Return[None, Module]]];
      Join @@ Table[w m, {m, all}, {w, {1, I, -1, -I}}]];
    haarValues[base_] := Module[{moving = Select[random, MemberQ[base[[All, 1]], #] &], u, bodies, degree, group, turn, d},
      If[Length[moving] != 1 || ! MemberQ[haarNames, First[moving]], Return[$Failed, Module]];
      u = First[moving]; d = Length[u /. base];
      bodies = Cases[{List @@ full, avgParts}, avgOf[x_] :> x, {0, Infinity}];
      If[! FreeQ[bodies, avgOf] || d < 2, Return[$Failed, Module]];
      degree = Max[0, haarDegree[#, u] & /@ bodies];
      group = haarGroup[d, degree];
      If[group === None, Return[$Failed, Module]];
      Join[{u -> First[group], spaceOf -> {ConstantArray[1./Length[group], Length[group]], Table[{u -> (u /. base) . m}, {m, group}]}}, DeleteCases[base, u -> _]]];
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
      sRules = (# -> Which[placedAt =!= None && ! FreeQ[placedAt, # -> _], # /. placedAt, intMode, RandomInteger[{1, 4}], True, drawScalar[#]]) & /@ scalarVars;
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
              fld = Which[fieldOverride =!= None, fieldOverride, looseReal && MemberQ[loose, s], "real", True, matField[s]],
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
              fld = Which[fieldOverride =!= None, fieldOverride, looseReal && MemberQ[loose, v], "real", True, matField[v]]},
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
              acc = Which[
                ! (MatrixQ[acc] && MatrixQ[nxt]), squeeze1[acc] * squeeze1[nxt],
                Dimensions[acc] === {1, 1} && Length[nxt] > 1, acc[[1, 1]] nxt,
                Length[acc] > 1 && Length[First[acc]] == 1 && Length[nxt] > 1, Transpose[Transpose[acc] . nxt],
                True, acc . nxt],
              {arg, Rest[List @@ e]}];
            acc],
        Head[e] === Plus,
          Module[{items = rec /@ List @@ e, wide},
            If[MemberQ[items, $Failed], $Failed,
              (* An outer product still written as one column takes the shape of the matrix it is added to. *)
              wide = SelectFirst[items, MatrixQ[#] && Length[#] > 1 && Length[First[#]] > 1 &, None];
              If[wide =!= None, items = If[MatrixQ[#] && Dimensions[#] === {Times @@ Dimensions[wide], 1}, Partition[Flatten[#], Length[First[wide]]], #] & /@ items];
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
        ! FreeQ[e, avgOf] && Head[e] === Boole,
          Replace[rec[First[e]], {True -> 1, False -> 0, _ -> $Failed}],
        ! FreeQ[e, avgOf] && MemberQ[{Greater, GreaterEqual, Less, LessEqual}, Head[e]],
          rec[And @@ (Head[e] @@@ Partition[List @@ e, 2, 1])],
        ! FreeQ[e, avgOf] && MemberQ[{And, Or, Not}, Head[e]],
          With[{items = rec /@ List @@ e}, If[AllTrue[items, MatchQ[#, True | False] &], Head[e] @@ items, $Failed]],
        (* A Dot inside has to be worked out as above, not by Wolfram on the columns as they are. *)
        ! FreeQ[e, avgOf | Dot] && MemberQ[{Abs, Arg, Re, Im, Conjugate, Sign, Log, Exp, Sin, Cos, Tan, Sinh, Cosh, Tanh, ArcTan, ArcSin, ArcCos, Erf, Erfc, Gamma, Max, Min, Norm}, Head[e]],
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

    (* The assumptions about what is in the step that can't be worked out at the values drawn, such as a distribution that has only a name
       or what holds for every function. The values may break them, so a difference found there says nothing. *)
    unread[vals_] := Module[{outcomes = Replace[spaceOf, vals], here, at, mine = varsOf[List @@ full], legible, bears},
      here = If[ListQ[outcomes], Join[First[Last[outcomes]], vals], vals];
      bears[part_] := IntersectingQ[varsOf[part], Join[mine, random]];
      legible[part_, values_] := Which[
        Head[part] === And, AllTrue[List @@ part, legible[#, values] &],
        MatchQ[part, HoldPattern[Element[_, _Matrices | _Vectors]]], True,
        Head[part] === Equal && Length[part] == 2, AllTrue[Flatten[{Quiet@evalMat[part[[1]], values], Quiet@evalMat[part[[2]], values]}], NumericQ],
        True, MatchQ[Quiet@evalMat[part, values], True | False]];
      Join[Select[Join[matAssumParts, moreAssum], bears[#] && ! legible[#, here] &],
        If[hasAvg, Select[avgParts, ! FreeQ[#, avgOf] && bears[#] && ! legible[#, vals] &], {}]]];

    runTrials[fieldOverride_: None, extraProp_: None, forceCommute_: False, maxTrials_: 7, intMode_: False] := Module[
      {sizesList = chooseSizes[], ok = 0, bad = None, vals, lv, rv, cmp, cv, diagSizes = {}, passedOver = 0},
      If[sizesList === {}, Return[{0, None, {}}, Module]];
      Do[
        If[i > maxTrials && (isEquation || ok >= maxTrials || passedOver == 0), Break[]];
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
            cv === True, If[satisfied[vals], ok++, passedOver++],
            cv === False, If[satisfied[vals], bad = {vals, False, True}; Break[], passedOver++],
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
                    Which[okI === None, Null, ! satisfied[vals], passedOver++, okI, ok++, True, bad = {vals, l, r}; Break[]]]]],
            True, Null]],
        {i, If[isEquation, 1, 15] maxTrials}];
      (* A comparison can hold by luck, so one or two points that meet the assumptions are no evidence. *)
      If[passedOver > 0 && ok < 3, ok = 0];
      {ok, bad, diagSizes}];

    (* The same, and then with numbers from each part of what the conditions allow them. *)
    pieces := pieces = With[{said = Select[Join[scalarAssumParts, moreAssum], ! isMatOrOpAssumQ[#] && FreeQ[#, Alternatives @@ Join[matSyms, vecSyms, dimSyms, dimBase]] &]},
      partsOf[said, Intersection[scalarVars, varsOf[List @@ full]], Select[scalarVars, TrueQ[Quiet@Simplify[Element[#, Integers], scalarAssum]] &], {}, {37}, False]];
    runAll[field_, prop_, commute_, trials_, intMode_] := Module[{ok, bad, used, more, at},
      {ok, bad, used} = runTrials[field, prop, commute, trials, intMode];
      If[pieces =!= None && bad === None,
        If[! pieces["all"], ok = 0];
        Do[If[bad === None && ok > 0,
            placedAt = at /. (s_ -> z_) :> (s -> If[IntegerQ[z], z, N[z]]);
            more = runTrials[field, prop, commute, 1, intMode];
            placedAt = None;
            bad = more[[2]];
            If[bad === None, If[more[[1]] == 0 && isEquation, ok = 0, ok += more[[1]]]]], {at, pieces["points"]}]];
      {ok, bad, used}];

    If[hasAvg && isEquation && tolerance === None && avgProof[apartBy],
      (* Means that nothing drawn can have may contradict each other, and then anything would follow. *)
      possible[] := AnyTrue[chooseSizes[], With[{vals = drawTrialValues[#, 1]}, vals =!= $Failed && satisfied[vals]] &];
      Return[averaged[If[FreeQ[avgParts, avgOf] || possible[] || Block[{flat = True}, possible[]],
        proved[], plainAnswer["UNSURE_ASSUMPTIONS", <||>]]], Module]];

    (* Main matrix trial run *)
    With[{finalOut = Module[{ok, bad, usedSizes, diag = <||>, cond = <||>, isCond = False, softer = None, fmtVal, fmtSmall, moving},
      (* Random numbers meet a false inequality now and then, so seven tests would let one pass by luck. Two sides are never equal by luck. *)
      {ok, bad, usedSizes} = runAll[None, None, commPairs =!= {}, If[isEquation, 7, 40], False];
      If[bad =!= None && bad[[1]] === "shapes", Return[plainAnswer["SHAPES", <||>], Module]];
      If[bad =!= None, With[{parts = unread[bad[[1]]]},
        If[parts =!= {}, Return[If[hasAvg, averaged, Identity][plainAnswer["UNREAD_ASSUMPTIONS", <|"unreadTeX" -> tex /@ Take[parts, UpTo[2]]|>]], Module]]]];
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
        If[hasAvg && IntersectingQ[random, haarNames], Return[averaged[If[ok > 0, plainAnswer["NUMERIC_OK", <|"points" -> ok, "domainKind" -> "unitaries", "sizes" -> sizesLabel, "only" -> ""|>], plainAnswer["INCONCLUSIVE", <||>]]], Module]];
        If[hasAvg, Return[averaged[If[ok > 0 && avgModel[] =!= None && avgModel[][[3]],
          plainAnswer["NUMERIC_OK", <|"points" -> ok, "domainKind" -> "averages", "sizes" -> sizesLabel, "only" -> ""|>], plainAnswer["INCONCLUSIVE", <||>]]], Module]];
        Return[If[ok > 0, plainAnswer["NUMERIC_OK", <|"points" -> ok, "domainKind" -> "matrices", "sizes" -> sizesLabel, "only" -> ""|>],
          plainAnswer["INCONCLUSIVE", <||>]], Module]];

      fmtVal[v_] := If[MatrixQ[v, NumericQ] && Length[v] > 4, "a " <> ToString[Length[v]] <> "×" <> ToString[Length[First[v]]] <> " matrix", fmtSmall[v]];
      fmtSmall[v_] := If[MatrixQ[v, NumericQ], text[Map[If[Abs[Im[#]] < 10^-9, Round[Re[#], 10^-5], Round[#, 10^-5]] &, v, {2}]],
        If[NumericQ[v], text[If[Abs[Im[v]] < 10^-9, Round[Re[v], 10^-5], Round[v, 10^-5]]], text[v]]];

      (* Where the context does not say that a number is positive, or whether a matrix is real, a paper may well mean it: Sqrt[c^2] == c, or
         |x|^2 == x . x. So a difference counts only if it is there for positive numbers and real entries as well. *)
      unsaid = Select[scalarVars, ! FreeQ[full, #] && ! TrueQ[Quiet@Simplify[Element[#, Reals], scalarAssum]] &];
      loose = Select[Join[matSyms, vecSyms], matField[#] === "untyped" && ! IntersectingQ[Lookup[matProps, #, {}], {"unitary", "hermitian", "antihermitian", "normal"}] &];
      If[unsaid =!= {} || loose =!= {},
        softer = Module[{again, with, tries, hit},
          again[reals_, positives_, plainQ_] := Block[{drawnReal = reals, drawnPositive = positives, looseReal = plainQ}, runAll[None, None, commPairs =!= {}, 5, False]];
          with = again[{}, unsaid, True];
          If[with[[2]] === None,
            tries = Join[If[loose === {}, {}, {{{}, {}, True}}], {{#}, {}, False} & /@ Take[unsaid, UpTo[4]], {{}, {#}, False} & /@ Take[unsaid, UpTo[4]],
              If[unsaid === {}, {}, {{unsaid, {}, False}, {{}, unsaid, False}}], If[unsaid === {} || loose === {}, {}, {{unsaid, {}, True}, {{}, unsaid, True}}]];
            hit = SelectFirst[tries, With[{got = again @@ #}, got[[1]] >= 3 && got[[2]] === None] &, None];
            If[hit === None, If[hasAvg, averaged, Identity][plainAnswer["INCONCLUSIVE", <||>]], With[{given = And @@ Join[Element[#, Reals] & /@ hit[[1]], # > 0 & /@ hit[[2]],
                If[hit[[3]], Function[s1, With[{d = findRoot /@ matDims[s1]}, If[MemberQ[vecSyms, s1], Element[s1, Vectors[First[d], Reals]], Element[s1, Matrices[d, Reals]]]]] /@ Select[loose, ! FreeQ[full, #] &], {}]]},
              If[hasAvg, averaged, Identity][plainAnswer["CONDITIONAL", <|"at" -> If[hasAvg, "", StringRiffle[Table[text[k] <> " = " <> text[Round[k /. bad[[1]], 10^-3] // N], {k, Take[If[hit[[3]], {}, unsaid], UpTo[3]]}], ", "]],
                "leftValue" -> fmtVal[bad[[2]]], "rightValue" -> fmtVal[bad[[3]]], "condition" -> text[given], "conditionTeX" -> tex[given], "conditionProved" -> False|>]]]], None]]];
      If[softer =!= None, Return[softer, Module]];

      (* Try finding a clean small integer 2x2 counterexample for readability when polynomial/rational. *)
      If[isEquation && ! hasRect && FreeQ[full, MatrixExp | MatrixLog],
        With[{r2 = runTrials[None, None, commPairs =!= {}, 6, True]},
          If[r2[[2]] =!= None && r2[[2]][[1]] =!= "shapes", bad = r2[[2]]]]];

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
              If[avgProof[groups] || Block[{apartBy = groups}, With[{got = runAll[None, None, False, 5, False]}, got[[1]] >= 3 && got[[2]] === None]],
                isCond = True;
                cond = <|"condition" -> text[given], "conditionTeX" -> tex[given], "conditionProved" -> avgProof[groups]|>]]];
          If[! isCond && AnyTrue[scalarVars, ! TrueQ[Quiet@Simplify[Element[#, Reals], scalarAssum]] &],
            With[{got = Block[{allReal = True}, runAll["real", None, False, 5, False]], given = Element[Alternatives @@ Select[scalarVars, ! FreeQ[full, #] &], Reals]},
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
            With[{rReal = runAll["real", None, commPairs =!= {}, 4, False]},
              If[rReal[[1]] >= 3 && rReal[[2]] === None,
                isCond = True;
                With[{s = First[untyped], d = findRoot /@ matDims[First[untyped]]},
                  cond = <|"condition" -> text[Element[s, Matrices[d, Reals]]],
                           "conditionTeX" -> tex[Element[s, Matrices[d, Reals]]],
                           "conditionProved" -> False|>]]]];
          (* 2. Commutativity check *)
          If[! isCond && Length[sqMats] >= 2 && commPairs === {},
            With[{rComm = runAll[None, None, True, 4, False]},
              If[rComm[[1]] >= 3 && rComm[[2]] === None,
                With[{p1 = sqMats[[1]], p2 = sqMats[[2]]},
                  cond = <|"condition" -> text[p1 . p2 == p2 . p1],
                           "conditionTeX" -> tex[p1 . p2 == p2 . p1],
                           "conditionProved" -> False|>]]]];
          (* 3. Hermitian check *)
          If[! isCond && cond === <||> && Length[sqMats] >= 1 && ! AnyTrue[sqMats, MemberQ[Lookup[matProps, #, {}], "hermitian" | "symmetric"] &],
            With[{rHerm = runAll[None, "hermitian", False, 4, False]},
              If[rHerm[[1]] >= 3 && rHerm[[2]] === None,
                With[{p1 = First[sqMats]},
                  cond = <|"condition" -> text[ConjugateTranspose[p1] == p1],
                           "conditionTeX" -> tex[ConjugateTranspose[p1] == p1],
                           "conditionProved" -> False|>]]]];
          (* 4. Unitary check *)
          If[! isCond && cond === <||> && Length[sqMats] >= 1 && ! AnyTrue[sqMats, MemberQ[Lookup[matProps, #, {}], "unitary" | "orthogonal"] &],
            With[{rUni = runAll[None, "unitary", False, 4, False]},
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

  (* Averages over a density that is stated, as in RandomQuantity[x, q[x]], beside integrals over the same variable. Each side becomes
     one integral over the whole domain, in which an average is the integral of the density times what is averaged. Equal integrands
     prove the step. To look for a counterexample the variable gets a few outcomes, and each function a positive value at each. A
     density written out as a formula makes ordinary integrals, given back as Hold[left, right] for the scalar engine. *)
  checkDensity[fullIn_Hold, isEquation_, extra_, answer_] := Module[
    {full = fullIn, parts = Join[assumParts, sumParts, Select[avgParts, ! FreeQ[#, avgOf] &], extra], vs = Join @@ densities[[All, 1]], qs = densities[[All, 2]], others, togetherQ, stop, params, named, fixName, rec, over, areaIn, slope, dens,
     whole, positive, logs, lin, freeOf, split, region, ranges, unsure, plainName, sides, op, known, orient, atomQ, moving, fixed, qAtoms, slopes, known1, proves, evalAt, draw, trials, state, vars, got, lift, heads, claimHolds, conds, box, split1},
    stop[] := Throw["stop", "density"];
    others = Complement[Flatten[Cases[avgParts, (Independent | RandomQuantity)[a___] :> Flatten[{a}], {0, Infinity}]], vs];
    If[! DuplicateFreeQ[vs] || ! AllTrue[vs, isName] || (others =!= {} && ! FreeQ[full, Alternatives @@ others]), Return[answer["INCONCLUSIVE", <||>], Module]];
    togetherQ = Length[densities] == 1 || MemberQ[Cases[avgParts, Independent[a___] :> Sort[Flatten[{a}]], {0, Infinity}], l_ /; SubsetQ[l, vs]];
    full = full /. {HoldPattern[Integrate[b_, r__]] :> areaIn[b, r], HoldPattern[D[e_, r__]] :> slope[e, r]};
    parts = parts /. HoldPattern[Integrate[b_, r__]] :> areaIn[b, r];
    (* What is said for every value of the variable is said at each of them. *)
    parts = parts /. {HoldPattern[ForAll[v_, b_]] /; SubsetQ[vs, Flatten[{v}]] :> b, HoldPattern[ForAll[v_, c_, b_]] /; SubsetQ[vs, Flatten[{v}]] :> Implies[c, b]};
    parts = Flatten[If[Head[#] === And, List @@ #, {#}] & /@ parts];
    plainName[h_] := h /. givenThat[f_, _] :> f;
    If[! FreeQ[full, _Sum | _Product | _Limit | _Series | Alternatives @@ matrixHeadsAll], Return[answer["INCONCLUSIVE", <||>], Module]];
    (* A parameter in a name, as in Subscript[q, \[Theta]][x], becomes an argument where it is differentiated by. *)
    params = DeleteDuplicates@Cases[full, slope[_, r__] :> (Replace[#, {v_, _} :> v] & /@ {r}), {0, Infinity}] // Flatten;
    fixName[e_] := e //. (h_?isIndexed)[args___] /; IntersectingQ[List @@ h, params] :> named[DeleteCases[h, Alternatives @@ params]][args, Sequence @@ Cases[h, Alternatives @@ params]];
    {full, parts, qs} = fixName /@ {full, parts, qs};
    dens[v_] := qs[[First@FirstPosition[densities[[All, 1]], l_ /; MemberQ[l, v]]]];
    whole[r__] := Module[{over1 = Replace[{r}, {v_, -Infinity, Infinity} :> v, {1}]}, over1 = Flatten[over1]; If[SubsetQ[vs, over1] && DuplicateFreeQ[over1], over1, stop[]]];
    rec[e_] := Which[
      AtomQ[e], e,
      Head[e] === areaIn, With[{b = rec[First[e]], in = whole @@ Rest[e]}, With[{rest = Complement[vs, in]},
        If[! FreeQ[b, over] || ! FreeQ[b, Alternatives @@ rest] && rest =!= {}, stop[], over[b Times @@ DeleteDuplicates[dens /@ rest]]]]],
      Head[e] === avgOf, With[{b = rec[First[e]]}, Which[
        freeOf[b], b,
        ! togetherQ && Count[densities[[All, 1]], l_ /; ! FreeQ[b, Alternatives @@ l]] > 1, stop[],
        True, over[b Times @@ qs]]],
      Head[e] === slope, Fold[Function[{f, r}, Module[{v, n, inner, stand},
        {v, n} = Replace[r, {{a_, k_Integer} :> {a, k}, a_ :> {a, 1}}];
        If[! isName[v] || MemberQ[vs, v] && ! FreeQ[f, over], stop[]];
        Nest[Function[g, inner = DeleteDuplicates@Cases[g, _over, {0, Infinity}]; stand = Table[Unique["part"], {Length[inner]}];
          D[g /. Thread[inner -> Through[stand[v]]], v] /. Join[Table[stand[[i]]'[v] -> over[D[inner[[i, 1]], v]], {i, Length[inner]}], Thread[Through[stand[v]] -> inner]]], f, n]]],
        rec[First[e]], List @@ Rest[e]],
      True, rec /@ e];
    freeOf[e_] := FreeQ[e /. over[_] -> 1, Alternatives @@ vs];
    (* \[Pi] with an argument is a paper's own function. *)
    atomQ[e_] := (unknownQ[e] || MatchQ[e, Pi[__]]) && ! MemberQ[{over, areaIn, slope}, Head[e]];
    (* A density is positive wherever its logarithm is taken. *)
    positive[x_] := atomQ[x] || NumericQ[x] && TrueQ[x > 0] || Head[x] === Power && positive[First[x]] || TrueQ[Quiet@TimeConstrained[Simplify[x > 0, assum], 0.5, False]];
    logs[e_] := e //. {Log[x_Times] /; AnyTrue[List @@ x, positive] :> Total[Log /@ Select[List @@ x, positive]] + If[AllTrue[List @@ x, positive], 0, Log[Select[x, ! positive[#] &]]],
      Log[Power[x_, k_]] /; positive[x] && x =!= E :> k Log[x], Log[Power[E, k_]] :> k};
    (* Constants in front, a sum split up, and the density itself giving 1. *)
    lin[e_, ones_] := FixedPoint[Function[x, Expand[logs[x] /. over[b_] :> With[{sum = Expand[logs[b]]},
      Total[Function[t, Module[{out = 1, in = 1},
        Scan[If[freeOf[#], out *= #, in *= #] &, If[Head[t] === Times, List @@ t, {t}]];
        out Times @@ (Which[# === Times @@ qs || MemberQ[ones, #], 1, slopes[#], 0, True, over[#]] & /@ split[in])]] /@ If[Head[sum] === Plus, List @@ sum, {sum}]]]]], e, 6];
    (* With independent variables, an integral of a product of one function of each is a product of integrals. *)
    split[in_] := If[Length[densities] == 1, {in}, With[{pieces = Table[Select[If[Head[in] === Times, List @@ in, {in}], ! FreeQ[#, Alternatives @@ l] &], {l, densities[[All, 1]]}]},
      If[Length[Join @@ pieces] =!= If[Head[in] === Times, Length[in], 1], {in}, Table[Times @@ pieces[[i]] Times @@ Delete[qs, i], {i, Length[qs]}]]]];
    slopes[in_] := MatchQ[in, Derivative[__][f_][a__] /; AnyTrue[qs, Head[#] === f && List @@ # === {a} &]] && in[[0, 0, 0]] === Derivative &&
      AllTrue[Range[Length[in]], FreeQ[in[[#]], Alternatives @@ vs] || (List @@ in[[0, 0]])[[#]] === 0 &];
    got = Catch[
      op = If[isEquation, Equal, Replace[full, {Hold[(h : Less | LessEqual | Greater | GreaterEqual | Equal | Unequal)[_, _]] :> h, _ :> stop[]}]];
      sides = If[isEquation, List @@ full, List @@ First[full]];
      sides = rec /@ sides;
      parts = Quiet[Catch[rec[#], "density"] & /@ parts];
      (* An assumption that can't be read might exclude any counterexample. *)
      unsure = MemberQ[parts, "stop"];
      parts = DeleteCases[parts, "stop" | True];
      (* A density given as a formula. *)
      If[FreeQ[{sides, qs}, _?atomQ, {0, Infinity}, Heads -> False] && Cases[{sides, qs}, _?atomQ, {0, Infinity}] === {},
        conds = Select[parts, ! FreeQ[#, Alternatives @@ vs] && FreeQ[#, Element | over] &];
        region = Function[v, {v, Replace[Quiet@within[Reduce[And @@ Select[conds, ! FreeQ[#, v] &], v, Reals], 2, None], {True -> {-Infinity, Infinity},
          (HoldPattern[Greater[v, a_]] | HoldPattern[GreaterEqual[v, a_]]) /; FreeQ[a, v] :> {a, Infinity}, (HoldPattern[Less[v, a_]] | HoldPattern[LessEqual[v, a_]]) /; FreeQ[a, v] :> {-Infinity, a},
          (HoldPattern[Inequality[a_, Less | LessEqual, v, Less | LessEqual, b_]] | HoldPattern[Less[a_, v, b_]] | HoldPattern[LessEqual[a_, v, b_]]) :> {a, b}, _ :> stop[]}]}] /@ vs;
        ranges = Flatten /@ region;
        If[! FreeQ[Rest /@ ranges, Alternatives @@ vs] || ! TrueQ[Quiet@within[Simplify[Integrate @@ Join[{Times @@ qs}, ranges, {Assumptions -> Select[assum && True, FreeQ[#, Alternatives @@ vs] &]}], assum] == 1, 6, False]], stop[]];
        (* The logarithm of a product or a power is taken apart, or the integral takes minutes. *)
        split1[b_] := If[FreeQ[b, Log], b, Quiet@within[Expand[PowerExpand[b, Assumptions -> assum && And @@ conds && And @@ (Element[#, Reals] & /@ vs)]], 2, b]];
        Throw[{"formula", If[isEquation, Hold @@ sides, With[{claim = op @@ sides}, Hold[claim]]] //. over[b_] :> With[{r = Sequence @@ ranges, c = split1[b]}, Integrate[c, r] /; True]}, "density"]];
      (* Relations between the functions, such as Bayes' rule, put one in terms of the others. *)
      known = {}; orient[a_, b_] := Which[a === b, Null, atomQ[a] && FreeQ[b, a], known = Append[known /. a -> b, a -> b], atomQ[b] && FreeQ[a, b], known = Append[known /. b -> a, b -> a], True, Null];
      Do[Replace[part //. known, HoldPattern[Equal[a_, b_]] /; FreeQ[{a, b}, over] :> orient[a, b]], {part, parts}];
      known1 = Cases[parts //. known, (HoldPattern[Equal[over[f_], 1]] | HoldPattern[Equal[1, over[f_]]]) :> f];
      sides = sides //. known; qs = qs //. known;
      proves[ones_] := op === Equal && Module[{gap = lin[First[sides] - Last[sides], ones], total},
        If[gap === 0 || TrueQ[Quiet@within[Simplify[gap == 0, scalarAssum], 3, False]], Return[True, Module]];
        (* Every constant is the average of itself, so what is left can stand under one integral. *)
        If[AnyTrue[If[Head[gap] === Plus, List @@ gap, {gap}], Count[#, _over, {0, Infinity}] > 1 || ! FreeQ[#, Power[_?(! FreeQ[#, over] &), _]] &], Return[False, Module]];
        total = Total[If[FreeQ[#, over], # Times @@ qs, # /. over[b_] :> b] & /@ If[Head[gap] === Plus, List @@ gap, {gap}]];
        TrueQ[Quiet@within[FullSimplify[total == 0, scalarAssum && And @@ (# > 0 & /@ DeleteDuplicates@Cases[total, _?atomQ, {0, Infinity}])], 4, False]]];
      If[proves[known1] && assumState === "fine", Throw[{"proved"}, "density"]];
      heads = DeleteDuplicates@Cases[{sides, qs, parts}, _?atomQ, {0, Infinity}];
      moving = Select[heads, ! FreeQ[#, Alternatives @@ vs] &]; fixed = Complement[heads, moving];
      (* Only functions of the variable itself can be given values outcome by outcome. *)
      If[! AllTrue[moving, Function[m, AllTrue[List @@ m, MemberQ[vs, #] || FreeQ[#, Alternatives @@ vs] &]]] ||
          AnyTrue[moving, Function[m, MatchQ[Head[Head[m]], _Derivative] && AnyTrue[Transpose[{List @@ m, List @@ m[[0, 0]]}], MemberQ[vs, First[#]] && Last[#] =!= 0 &]]] ||
          AnyTrue[Cases[sides, over[b_] :> b, {0, Infinity}], FreeQ[#, Alternatives @@ moving] &] || Length[densities] > 1 || ! atomQ[First[qs]], stop[]];
      vars = Complement[varsOf[{sides, parts} /. (# -> 1 & /@ heads)], vs];
      draw[ones_, k_] := Module[{values = <||>, row},
        Do[row = If[MatchQ[Head[Head[m]], _Derivative], RandomReal[{-1, 1}, k], RandomReal[{0.1, 2.}, k]];
          Which[m === First[qs] || MemberQ[ones, m], row = row/Total[row], slopes[m], row = row - Mean[row]];
          values[m] = row, {m, moving}];
        {Join[Table[Append[Table[m -> values[m][[i]], {m, moving}], Nothing], {i, k}]],
          Join[(# -> RandomReal[{0.2, 2.5}]) & /@ fixed, (# -> With[{x = RandomReal[{0.3, 2.5}]}, Which[TrueQ[Quiet@Simplify[Element[#, Integers], scalarAssum]], RandomInteger[{1, 5}],
            Quiet@Simplify[# > 0, scalarAssum] === False, -x, True, x]]) & /@ vars],
          Table[(# -> RandomReal[{0.2, 2.5}]) & /@ vs, {k}]}];
      evalAt[e_, {rows_, still_, at_}] := Quiet[e /. over[b_] :> With[{c = evalAt[b, {rows, {}, at}]}, Sum[(c /. rows[[i]]) /. at[[i]] /. still, {i, Length[rows]}]] /. still];
      (* {points that agree, None or a point where the sides differ}. An assumption that can't be read off the values spoils the test. *)
      trials[ones_] := Module[{agree = 0, bad = None, tries = 0, at, l, r, met, k},
        within[While[bad === None && agree < 8 && tries < 60, tries++;
          k = RandomInteger[{2, 4}]; at = draw[ones, k];
          met = Function[part, If[FreeQ[part /. over[_] -> 1, Alternatives @@ vs], evalAt[part, at],
              And @@ Table[Quiet[part /. at[[1, i]] /. at[[3, i]] /. at[[2]]], {i, k}]]] /@ (parts //. known);
          met = met /. HoldPattern[Equal[a_?NumericQ, b_?NumericQ]] :> Abs[a - b] <= 10^-8 (1 + Abs[a]);
          If[! FreeQ[met, False], Continue[]];
          If[! AllTrue[met, TrueQ], stop[]];
          {l, r} = evalAt[#, at] & /@ sides;
          If[! NumericQ[l] || ! NumericQ[r], stop[]];
          claimHolds = Which[op === Equal, Abs[l - r] <= 10^-8 (Abs[l] + Abs[r] + 10^-3), op === Unequal, Abs[l - r] > 10^-8, MemberQ[{LessEqual, GreaterEqual}, op], op[l, r] || Abs[l - r] <= 10^-9 (1 + Abs[l]), True, op[l, r]];
          If[TrueQ[claimHolds], agree++, bad = {l, r, k}]], 6, Null];
        {agree, bad}];
      state = trials[Join[known1, Select[moving, ! MatchQ[Head[Head[#]], _Derivative] &]]];
      If[state[[2]] =!= None && unsure, stop[]];
      If[state[[2]] =!= None,
        (* p[x], p[y, x] and p[y] are different densities under one name, and a paper takes the rules between them as read. *)
        With[{shared = Select[GatherBy[DeleteCases[heads, _?(MatchQ[Head[Head[#]], _Derivative] &)], plainName[Head[#]] &], Length[#] > 1 && FreeQ[known[[All, 1]], plainName[Head[First[#]]]] && FreeQ[Cases[parts, _Equal], plainName[Head[First[#]]]] &]},
          Throw[{If[shared === {}, "differs", "unrelated"], state[[2]], plainName[Head[First[#]]] & /@ shared}, "density"]]];
      If[state[[1]] == 0, stop[]];
      (* Values that meet every assumption show that they can hold together. *)
      If[proves[known1], Throw[{"proved"}, "density"]];
      state = trials[known1];
      If[state[[2]] =!= None && unsure, stop[]];
      If[state[[2]] =!= None,
        With[{one = SelectFirst[Select[moving, # =!= First[qs] && ! MatchQ[Head[Head[#]], _Derivative] &], trials[Append[known1, #]][[2]] === None &, None]},
          If[one === None, stop[], Throw[{"if", state[[2]], one, proves[Append[known1, one]]}, "density"]]]];
      (* The numbers beside the densities were drawn from one part only of a condition with cases. *)
      If[partsOf[scalarAssumParts, Intersection[vars, varsOf[sides]], {}, {}, {37}, True] =!= None, stop[]];
      {"agrees", state[[1]]}, "density"];
    lift[pair_] := <|"at" -> "", "leftValue" -> text[N[pair[[1]]]], "rightValue" -> text[N[pair[[2]]]], "outcomes" -> pair[[3]], "relation" -> If[isEquation, "", "claim"]|>;
    With[{taken = <|"randomTeX" -> tex /@ vs, "densityTeX" -> tex /@ densities[[All, 2]]|>},
      Switch[got,
        {"formula", _}, got[[2]],
        {"proved"}, answer["VERIFIED", taken],
        {"differs", __}, answer["COUNTEREXAMPLE", Join[taken, lift[got[[2]]]]],
        {"unrelated", __}, answer["UNRELATED", Join[taken, lift[got[[2]]], <|"namesTeX" -> tex /@ got[[3]]|>]],
        {"if", __}, answer["CONDITIONAL", Join[taken, lift[got[[2]]], With[{f = got[[3]], v = Sequence @@ vs}, <|"condition" -> text[HoldForm[Integrate[f, v] == 1]], "conditionTeX" -> tex[HoldForm[Integrate[f, v] == 1]], "conditionProved" -> got[[4]]|>]]],
        {"agrees", _}, answer["NUMERIC_OK", Join[taken, <|"points" -> got[[2]], "domainKind" -> "averages", "only" -> ""|>]],
        _, answer["INCONCLUSIVE", taken]]]];

  (* "claimed" marks a step that is nothing but its equations: they are what is to be shown, so they can't also be taken as given. *)
  checkOne[stated_Hold, tolerance_, equationIn_Hold : Hold[], claimed_ : False] := Module[
    {held = stated, notNumbers = False, patience = 1, solved = None, worked = None, name, found, solving, goal, told = None, written, verdict, statement = "", decided = "", evalExpr = "", evalOut = "", asked = False, eliminated = {}, plainAnswer, deltaLeft, plainly, unheld, evidence, ran, list, working, conditionProof, qualified, listed = {}, lacking = None, holdsIf = None, failsAt, proved, refuted, safely, side, numL, numR, rough, counted, answer, isEquation, full, start = AbsoluteTime[], sides, lhs, rhs, diff, zero, simp, own, vars, implied, reals, ints, negOnly, posOnly,
      manyValued = False, matricesNamed, unnamed = False, ruled = None, startFrom = None, holding = {}, searching = False, underSign = True, holdsIfZero, heldFar, placed, inRange = True, okParts = 0, okTurned = 0, parted = None, partsMissed = False, partsNegative = False, tryParts, signed, open, draw, compare, sample, allowedQ, meets, underEquations, bySigns, tied, premised, solvedRules = {}, ofMatrices, premises, farValues, exactly, farPoints, particular, point, diagnose, under, bad = None, okPos = 0, okSigned = 0, okReal = 0, okComplex = 0, claim, result},
    isEquation = Length[stated] == 2;
    full = substitute[exact[held]];
    plainAnswer[tag_, extra_] := Join[<|"tag" -> If[tag === "NUMERIC_OK" && deltaLeft[], "DELTA", tag],
      "statement" -> statement, "decided" -> decided, "asWritten" -> asked,
      "evaluated" -> evalExpr, "evaluatedResult" -> evalOut, "evidence" -> listed,
      "readLeft" -> tex[HoldForm @@ stated[[{1}]]], "readRight" -> If[isEquation, tex[HoldForm @@ stated[[{2}]]], ""],
      "usedLeft" -> If[ValueQ[lhs], text[lhs], ""], "usedRight" -> If[ValueQ[rhs], text[rhs], ""],
      "givenTeX" -> Table[tex[Extract[equationIn, i, HoldForm]], {i, Length[equationIn]}], "solvedTeX" -> If[solved === None, "", tex[solved]],
      "workedTeX" -> Which[decided === "True", "", worked =!= None, StringRiffle[tex /@ worked, ",\\quad "], ValueQ[lhs] && ValueQ[rhs], With[{a = lhs, b = rhs}, tex[HoldForm[a == b]]], True, ""],
      "seconds" -> Round[AbsoluteTime[] - start, 0.01]|>, extra];
    (* A delta function is zero at every point drawn, so sides that agree there show nothing. Looked for in the sides as they were
       worked out, where an integral has used it up, or in the step as written if they never were. *)
    deltaLeft[] := If[ValueQ[lhs] && ValueQ[rhs], ! FreeQ[{lhs, rhs}, DiracDelta],
      ! FreeQ[full, DiracDelta] || ! FreeQ[Cases[full, HoldPattern[D[e_, ___]] :> Hold[e], {0, Infinity}], HeavisideTheta]];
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
      If[form === None || ! TrueQ[Quiet@within[ReleaseHold[Last[form]], 6 patience, None]], Return[False, Module]];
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
    (* Two sides that only the definitions make alike restate one, whatever they are made of. *)
    If[isEquation && equationIn === Hold[] && held[[{1}]] =!= held[[{2}]] && full[[{1}]] === full[[{2}]], Return[answer["BY_DEFINITION"], Module]];
    If[(! isEquation || held[[{1}]] =!= held[[{2}]]) && tooEarly[{full, equationIn}, assumParts], Return[answer["INCONCLUSIVE"], Module]];
    (* Route abstract non-commuting operator algebra to Engine A and abstract matrix/vector steps to Engine B.
       Also handle LLM plans that list commutator/anticommutator or matrix-property relations inside step.equations. *)
    With[{routed = Module[{eqExtra, origMatAssums = matAssumParts, localMatAssums, ncAssums, ncSyms, hasNC, declaredMatVec, hasAbstractMatrix, out = None},
      eqExtra = If[equationIn === Hold[], {},
        Flatten[If[Head[#] === And, List @@ #, {#}] & /@ (List @@ substitute[exact[equationIn]])]];
      If[densities =!= {} && (! FreeQ[full, avgOf] || ! FreeQ[Cases[full, HoldPattern[Integrate[_, r__]] :> Hold[r], {0, Infinity}], Alternatives @@ Flatten[densities[[All, 1]]]]),
        out = checkDensity[full, isEquation, Select[eqExtra, FreeQ[#, avgHeads] &], plainAnswer];
        If[Head[out] =!= Hold, Return[out, Module]];
        held = full = out; out = None];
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
    (* The left side as written: an integral that comes to a bare symbol is no name to solve for. *)
    solving = equationIn =!= Hold[] && isEquation && With[{first = Extract[full, {1}, HoldComplete]},
      MatchQ[first, HoldComplete[s_ /; Head[Unevaluated[s]] === symHead && ! NumericQ[s]]] ||
      MatchQ[first, HoldComplete[h_[___] /; MemberQ[indexedHeads, h]]]];
    (* An equation that is itself the claim says what a name is only where nothing else does. Else it is to be shown. *)
    If[solving && claimed && With[{it = ReleaseHold[full[[{1}]]]}, ! FreeQ[{full[[{2}]], Cases[assumParts, _Equal, {0, Infinity}]}, it]], solving = False];
    (* A name on the left is solved for. Any other left side is compared where the equations hold. *)
    premised = equationIn =!= Hold[] && (solving || ! claimed);
    If[premised && isEquation,
      If[AnyTrue[Range[Length[equationIn]], MatchQ[{held, Extract[equationIn, #, Hold]}, {Hold[a_, b_], Hold[a_ == b_] | Hold[b_ == a_]}] &],
        Return[answer["BY_ASSUMPTION"], Module]];
      If[solving, name = ReleaseHold[full[[{1}]]]];
      worked = Quiet@within[List @@ (Function[e, e, HoldAll] /@ substitute[exact[equationIn]]), 8, $Aborted];
      If[! ListQ[worked], worked = None; Return[answer["UNSOLVED"], Module]]];
    (* A matrix known by name is not a number, so equations about one are no premises for the scalar proof. *)
    matricesNamed = premised && ! FreeQ[{full, equationIn}, Alternatives @@ Flatten@Cases[matAssumParts, HoldPattern[Element[m_, _Matrices | _Vectors]] :>
      Select[If[MemberQ[{Alternatives, List}, Head[m]], List @@ m, {m}], isName], {0, Infinity}]];
    ofMatrices = matricesNamed && ! solving;
    premises = If[worked === None || ofMatrices, {}, worked];
    If[equationIn =!= Hold[] && tolerance === None,
      If[isEquation && held[[{1}]] === held[[{2}]], Return[answer["SAME_TEXT"], Module]];
      goal = If[isEquation, ReleaseHold[full[[{1}]]] == ReleaseHold[full[[{2}]]], ReleaseHold[full]];
      told = decide[Join[assumParts, premises], goal];
      written = asWritten[If[premises === {}, Hold[], equationIn], If[isEquation, Replace[held, Hold[a_, b_] :> Hold[a == b]], held], Resolve];
      verdict = If[written === None, None, Quiet@within[ReleaseHold[Last[written]], 10, $Aborted]];
      If[MatchQ[verdict, True | False],
        statement = First[written]; asked = True,
        statement = shownText[told["ask"]];
        (* With nothing to put in, that is the statement that has just run out of time. *)
        If[! (written =!= None && verdict === $Aborted && rules === {} && told["plain"] === {}),
          verdict = Quiet@within[ReleaseHold[told["ask"]], 10, $Aborted]]];
      decided = Switch[verdict, True, "True", False, "False", _, "Undecided"];
      If[decided === "True",
        (* Premises that can't hold together would imply anything. *)
        Return[Switch[within[holdTogether[{told["premise"]}], 6, "unknown"],
          "clash", answer["CONTRADICTORY"], "fine", proved[], _, answer["UNSURE_ASSUMPTIONS"]], Module]]];
    If[solving,
      found = solveFor[name, worked, ReleaseHold[full[[{2}]]],
        Cases[equationIn, HoldPattern[D[_, {v_, _}]] | HoldPattern[D[_, v_]] :> v, {0, Infinity}]];
      If[found === None,
        If[matricesNamed, Return[answer["UNSOLVED"], Module]];
        (* No single formula for it, as for a root. It is then compared at values that meet the equations, as one of the quantities. *)
        manyValued = True;
        With[{unknown = name}, full = full /. Hold[_, r_] :> Hold[unknown, r]],
        solved = found[[1]]; eliminated = Prepend[found[[2]], name]; solvedRules = found[[3]];
        With[{solution = solved}, full = full /. Hold[_, r_] :> Hold[solution, r]]]];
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
    (* A sum, integral or limit of matrices known only by name can be proved here, but not tested: a number put in for a matrix is
       another statement, and that such a limit comes out indeterminate says nothing of the real one. *)
    notNumbers = ! FreeQ[full, Alternatives @@ Flatten@Cases[matAssumParts, HoldPattern[Element[lhs_, _Matrices | _Vectors]] :>
      Select[If[MemberQ[{Alternatives, List}, Head[lhs]], List @@ lhs, {lhs}], isName], {0, Infinity}]];
    (* Wolfram proves such a step soon or not at all. *)
    If[notNumbers, patience = 1/3];
    (* Sums, products and integrals of what is known only by name go by general rules. *)
    unnamed = isEquation && equationIn === Hold[] && tolerance === None && ! notNumbers && ! FreeQ[full, Integrate | Sum | Product] &&
      FreeQ[full, Alternatives @@ matrixHeadsAll];
    If[unnamed,
      ruled = Quiet@within[quodRules[full, Join[assumParts, sumParts], avgOf], 8, None];
      If[AssociationQ[ruled] && KeyExistsQ[ruled, "proved"],
        Return[If[assumState === "fine" || AssociationQ[Quiet@within[quodRules[full, trusted, avgOf], 8, None]] && KeyExistsQ[quodRules[full, trusted, avgOf], "proved"],
          answer["VERIFIED"], answer["UNSURE_ASSUMPTIONS"]], Module]];
      (* What was seen to differ is not proved by waiting. *)
      If[AssociationQ[ruled] && KeyExistsQ[ruled, "differs"], patience = 1/3]];
    (* An integral or sum that takes Wolfram too long is left inert, for the numerical check. *)
    side[k_] := Quiet@within[Assuming[assum, ReleaseHold[full[[{k}]]]], 8 patience, within[Assuming[assum, ReleaseHold[full[[{k}]] /. inert]], 3 patience, $Aborted]];
    sides = {side[1], side[2]};
    If[MemberQ[sides, $Aborted], Return[answer["TIMEOUT"], Module]];
    {lhs, rhs} = sides;
    (* With a remainder such as O[x]^3, the sides are equal where their difference has no term below it. *)
    If[! FreeQ[full, O | SeriesData], Return[byOrder[lhs, rhs, answer], Module]];
    {numL, numR} = apart /@ (sides /. inert);
    rough = ! FreeQ[{numL, numR}, areaOf | sumOf | productOf];
    If[! FreeQ[{numL, numR} /. (areaOf | sumOf | productOf)[__] :> 1, $Failed | Indeterminate | ComplexInfinity | _DirectedInfinity],
      Return[answer[If[notNumbers, "INCONCLUSIVE", "UNDEFINED"]], Module]];
    If[Dimensions[Replace[lhs, Except[_List] :> 0]] =!= Dimensions[Replace[rhs, Except[_List] :> 0]] && ListQ[lhs] && ListQ[rhs],
      Return[answer["SHAPES"], Module]];
    If[AnyTrue[Join[assumParts, sumParts], MatchQ[#, Equal[lhs, rhs] | Equal[rhs, lhs]] &], Return[answer["BY_ASSUMPTION"], Module]];
    diff = Flatten[{lhs - rhs}];
    zero = And @@ Thread[diff == 0];
    If[tolerance === None,
      (* The step as written comes first, since it can be read and run as it stands. Where it isn't True, the sides are compared. *)
      If[equationIn === Hold[] && plainly[Replace[held, Hold[a_, b_] :> Hold[a == b]]], Return[proved[], Module]];
      evalExpr = With[{z = zero, a = assum}, unheld[text[If[a === True, HoldForm[FullSimplify[z]], HoldForm[FullSimplify[z, a]]]]]];
      simp = Quiet@within[FullSimplify[zero, assum], 6 patience, $Aborted];
      evalOut = Which[simp === $Aborted, "$Aborted (tested numerically)", True, text[simp]];
      If[TrueQ[simp],
        If[solving || equationIn === Hold[], working[Hold[]]];
        Return[proved[], Module]];
      If[MatchQ[simp, ConditionalExpression[True, _]], holdsIf = Last[simp]];
      (* What is said of a sum is used with a symbol in place of each sum. *)
      If[sumParts =!= {} && assumState === "fine" && Module[{all = Flatten[If[Head[#] === And, List @@ #, {#}] & /@ sumParts], sums, stand},
        sums = DeleteDuplicates@Cases[{all, zero}, _Sum | _Product, {0, Infinity}];
        stand = Thread[sums -> Table[Module[{sum}, sum], {Length[sums]}]];
        TrueQ[Quiet@within[FullSimplify[zero /. stand, scalarAssum && And @@ (all /. stand)], 3, False]]], Return[proved[], Module]]];
    (* With equations, a step is wrong only at values that meet them, and none have been looked for here. *)
    If[notNumbers, Return[If[simp === False && ! premised, refuted[], answer["INCONCLUSIVE"]], Module]];
    (* What the assumptions say of each symbol. "open" ones have no domain stated; "signed" ones are real, of either sign. *)
    own = varsOf[{numL, numR}];
    (* A sum or product runs up to a whole number. *)
    counted = Intersection[own, varsOf[Cases[{numL, numR}, (sumOf | productOf)[_, ranges__] :> {ranges}, {0, Infinity}]]];
    (* The place of a term by which a sum is differentiated is one of those that the sum has. *)
    placed = Intersection[own, varsOf[Cases[full, HoldPattern[D[_, by__]] :> Cases[Replace[{by}, {t_, _} :> t, {1}], t_ /; ! AtomQ[t] :> List @@ t], {0, Infinity}]]];
    counted = Union[counted, placed];
    inRange = And @@ Flatten[Cases[full, HoldPattern[(Sum | Product)[_, ranges__]] :> Cases[{ranges}, {_, lo_, hi_} /; SubsetQ[own, varsOf[{lo, hi}]] :> (lo <= # <= hi & /@ placed)], {0, Infinity}]];
    vars = DeleteDuplicates@Join[own, varsOf[assumParts]];
    implied[c_] := Quiet@TimeConstrained[Simplify[c, assum], 1, c];
    reals = Select[vars, TrueQ[implied[Element[#, Reals]]] &];
    ints = Select[vars, MemberQ[counted, #] || TrueQ[implied[Element[#, Integers]]] &];
    negOnly = Select[vars, implied[# > 0] === False &];
    posOnly = Select[vars, implied[# < 0] === False &];
    open = Select[own, ! MemberQ[reals, #] && ! MemberQ[counted, #] &];
    signed = Select[own, MemberQ[reals, #] && ! MemberQ[counted, #] && ! MemberQ[negOnly, #] && ! MemberQ[posOnly, #] &];
    allowedQ[at_] := With[{met = Quiet[assum /. at]},
      met =!= False && TrueQ[inRange /. at] && (underSign === True || TrueQ[Quiet[underSign /. at]]) && FreeQ[met, (Less | LessEqual | Greater | GreaterEqual | Inequality)[___, _Complex, ___]] && meets[at]];
    (* What was solved for has the value the equations give it, not one drawn for it, and the assumptions must hold there. *)
    meets[at_] := Which[! premised, True,
      (* With nothing solved for, a point counts only if it is seen to meet every equation, rounded values included. *)
      ! solving, AllTrue[Join[worked, assumParts], TrueQ[Quiet[# /. at]] &],
      (* What was worked out as if two symbols were free of each other says nothing at any values. *)
      tied[], False,
      True, Module[{free, point},
      free = DeleteCases[at, (s_ -> _) /; MemberQ[eliminated, s]] /. (s_ -> z_Real) :> (s -> Rationalize[z, 0]);
      point = Join[(First[#] -> (Last[#] /. free)) & /@ solvedRules, free];
      AllTrue[Join[assumParts, Select[worked, Head[#] =!= Equal &]],
        With[{m = Quiet[# /. point]}, m =!= False && FreeQ[m, (Less | LessEqual | Greater | GreaterEqual | Inequality)[___, _Complex, ___]]] &]]];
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
    sample[flips_, turned_] := Module[{groups, count = 0, tries = 0, flipped, at, got, beside},
      groups = If[flips === {}, {{}}, Join[List /@ flips, {flips}, Table[RandomSample[flips, RandomInteger[{1, Length[flips]}]], 3]]];
      (* With x > y, x is negative only where y is, though the step doesn't speak of y. *)
      beside = Select[Complement[vars, own], (MemberQ[reals, #] || IntersectingQ[flips, open]) && ! MemberQ[negOnly, #] && ! MemberQ[posOnly, #] &];
      If[flips =!= {} && beside =!= {}, groups = Join[groups, Join[#, beside] & /@ Append[List /@ flips, flips]]];
      within[
        While[bad === None && count < If[own === {}, 1, Max[If[rough, 4, 8], Length[groups]]] && tries < 120,
          tries++;
          flipped = groups[[Mod[tries - 1, Length[groups]] + 1]];
          at = (# -> draw[#, flipped, turned]) & /@ vars;
          If[allowedQ[at],
            got = compare[at];
            Which[got === None, Null, First[got], count++, True, bad = {at, Intersection[flipped, own], got[[2]], got[[3]]}]]],
        If[rough, 12, 4], Null];
      If[bad === None && ! rough && turned === {} && own =!= {}, within[count += farPoints[flips], 4, Null]];
      count];
    (* Points from each part of what the conditions allow, up to the first at which the sides differ. *)
    tryParts[] := Module[{got, here},
      parted = partsOf[DeleteCases[Join[premises, assumParts, # >= 1 & /@ counted, {inRange}], True], own, ints, open, farValues, rough];
      If[parted === None, Return[Null, Module]];
      partsMissed = ! parted["all"];
      here[at_, l_, r_] := {at /. (s_ -> z_) :> (s -> If[IntegerQ[z], z, N[z]]), Select[own, TrueQ[Re[N[# /. at]] < 0] &], l, r};
      If[! TrueQ[within[
          Do[If[bad === None,
              got = compare[at];
              Which[
                got === None, If[FreeQ[Quiet[N[{lhs, rhs} /. at]], Indeterminate | _DirectedInfinity], partsMissed = True],
                First[got], okParts++; partsNegative = partsNegative || AnyTrue[own, TrueQ[N[# /. at] < 0] &],
                True, bad = here[at, got[[2]], got[[3]]]]], {at, parted["points"]}]; True, If[rough, 14, 5], False]], partsMissed = True];
      If[bad === None && ! rough,
        within[Do[If[bad === None, got = exactly[at]; Which[got === None, Null, First[got], okParts++, True, bad = here[at, got[[2]], got[[3]]]]], {at, parted["far"]}], 3, Null]]];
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
    (* A derivative or integral of a symbol that an equation ties to its variable, as D[y, x] with y == x^2, was worked out as if
       the two were free of each other. *)
    tied[] := Module[{calculus, linked, all},
      all = Cases[List @@ (Hold /@ substitute[exact[equationIn]]), e_Hold /; FreeQ[e, D | Derivative | Integrate | Limit | Series | Sum | Product] :>
        Cases[e, s_ /; Head[Unevaluated[s]] === symHead && ! NumericQ[s] :> HoldComplete[s], {0, Infinity}, Heads -> False]];
      calculus = Cases[{full, equationIn}, HoldPattern[(D | Integrate | Limit | Series | Sum | Product)[body_, spec__]] :>
        {Cases[Hold[body], s_ /; Head[Unevaluated[s]] === symHead && ! NumericQ[s] :> HoldComplete[s], {0, Infinity}, Heads -> False],
          Cases[Hold[spec], ({s_, ___} | (s_ -> _) | s_) /; Head[Unevaluated[s]] === symHead :> HoldComplete[s], {1}]}, {0, Infinity}];
      linked[symbols_] := FixedPoint[Function[known, Union[known, Flatten[Select[all, Intersection[#, known] =!= {} &]]]], symbols];
      ! FreeQ[{full, equationIn}, Dt] || AnyTrue[calculus, Function[c, Intersection[Complement[First[c], Last[c]], linked[Last[c]]] =!= {}]]];
    (* A step checked with equations, whose left side isn't a name to solve for. It is proved from them, or compared at values that
       meet every one of them and every assumption: some are drawn, and the rest follow from the equations. Where no such values are
       found it stays open. *)
    underEquations[] := Module[{all, proof, calls, stands, plain, equal, other, l, r, inEquations, atoms, signable, unstated, open2,
      solutions = {}, choices, got, complete = True, attempt, test, shown, conditional, signs, holdsAt, result, count = 0, negatives = False, nought = {},
      tolerated, names, at, split, byCases, meetsAll, alsoFits, wrongAt, pieces, missedOne = False, inner = 0, tryAt},
      all = Flatten[If[Head[#] === And, List @@ #, {#}] & /@ Join[If[worked === None, {}, worked], assumParts]];
      all = Flatten[If[MatchQ[#, Equal[_List, _List]], Quiet@Check[Thread[#], #], #] & /@ DeleteCases[all, True]];
      If[ofMatrices || MemberQ[all, False], Return[answer["INCONCLUSIVE"], Module]];
      If[tolerance === None && startFrom === None,
        proof = With[{z = zero, given = And @@ all}, Quiet@within[FullSimplify[z, given], 6, $Aborted]];
        (* Resolve also counts the points where neither side has a value, so its False doesn't outweigh this proof. *)
        If[TrueQ[proof] && within[holdTogether[all], 6, "unknown"] === "fine", decided = ""; Return[proved[], Module]]];
      (* A function, derivative or transform is one more quantity, as in decide. *)
      calls = DeleteDuplicates@Cases[{all, lhs, rhs}, e_ /; MatchQ[e, _FourierTransform | _LaplaceTransform] || isIndexed[e] || unknownQ[e], {0, Infinity}];
      (* What the equations say of f at x they may say of f elsewhere too, and a value of it that they don't name can't be drawn. *)
      names = Replace[#, {Derivative[__][f_][___] :> f, f_[___] :> f}] &;
      inEquations = Select[calls, ! FreeQ[all, #] &];
      If[AnyTrue[Complement[Select[calls, ! FreeQ[{lhs, rhs}, #] && ! isIndexed[#] &], inEquations],
          MemberQ[names /@ Select[inEquations, ! isIndexed[#] &], names[#]] &], Return[answer["INCONCLUSIVE"], Module]];
      If[tied[], Return[answer["INCONCLUSIVE"], Module]];
      stands = Table[Module[{value}, value], {Length[calls]}];
      plain[e_] := e /. Thread[calls -> stands];
      {all, l, r} = {plain /@ all, plain[numL], plain[numR]};
      equal = Select[all, Head[#] === Equal &];
      other = Select[all, Head[#] =!= Equal &];
      atoms = DeleteDuplicates@Join[varsOf[all], varsOf[{l, r}]];
      (* Which quantities the equations give: every choice that can be solved, so that no case of them is missed by one choice. *)
      choices = If[equal === {}, {{}},
        Join @@ Table[Subsets[varsOf[equal], {n}], {n, Min[Length[equal], Length[varsOf[equal]]], 1, -1}]];
      Do[
        If[Length[solutions] < 6 && AbsoluteTime[] < stopAt,
          If[choice === {}, AppendTo[solutions, {{}, {{}}}],
            got = Quiet@within[Check[{Solve[equal, choice], True}, {Solve[equal, choice], False}], 4, $Aborted];
            If[MatchQ[got, {{{__Rule}..}, _}] && AllTrue[First[got], Sort[First /@ #] === Sort[choice] && FreeQ[Last /@ #, Alternatives @@ choice] &],
              AppendTo[solutions, {choice, First[got]}]; complete = complete && Last[got]]]],
        {choice, Take[choices, UpTo[30]]}];
      (* A condition with cases, as |x| == |y| or p || q: each of them is tried too. *)
      pieces = partsOf[If[startFrom === None, all, DeleteCases[Join[all, # >= 1 & /@ counted, {inRange}], True]], Select[atoms, ! FreeQ[{l, r}, #] &], ints,
        Select[atoms, ! TrueQ[implied[Element[# /. Thread[stands -> calls], Reals]]] &], farValues, rough];
      If[pieces =!= None, missedOne = ! pieces["all"]];
      If[solutions === {} && (pieces === None || pieces["points"] === {}), Return[answer["UNSOLVED"], Module]];
      If[solutions === {}, complete = False];
      tolerated = Which[tolerance =!= None, tolerance, rough, 10^-8, True, 10^-15];
      (* What the equations and assumptions leave for one quantity, case by case, with what holds of the others in each. The claim is
         proved where it follows in every case. *)
      split[q_, x_] := Which[
        Head[x] === Or, Join @@ (split[q, #] & /@ List @@ x),
        Head[x] === And && ! AnyTrue[List @@ x, MatchQ[#, q == _ | _ == q] &] && AnyTrue[List @@ x, Head[#] === Or && ! FreeQ[#, q] &],
          With[{at = FirstPosition[List @@ x, _?(Head[#] === Or && ! FreeQ[#, q] &), None, {1}, Heads -> False]},
            Join @@ (split[q, And @@ Append[Delete[List @@ x, at], #]] & /@ List @@ x[[First[at]]])],
        True, {If[Head[x] === And, List @@ x, {x}]}];
      byCases[claimed_, given_] := AnyTrue[SortBy[varsOf[equal], Boole[! FreeQ[l, #]] &], Function[q, Module[{cases, follows},
        cases = Quiet@within[Reduce[given, q], 1, $Aborted];
        If[MemberQ[{$Aborted, True, False}, cases] || ! FreeQ[cases, Reduce | Exists | ForAll | C], Return[False, Module]];
        cases = split[q, cases];
        follows[c_, rest_] := TrueQ[c] || TrueQ[Quiet@within[FullSimplify[c, rest], 1, False]];
        Length[cases] <= 12 && AllTrue[cases, Function[parts, With[{value = Replace[SelectFirst[parts, MatchQ[#, q == _ | _ == q] &, None], (q == x_ | x_ == q) :> x]},
          Which[
            value === None, follows[claimed, And @@ parts && given],
            ! FreeQ[value, q], False,
            True, With[{c = claimed /. q -> value, known = given /. q -> value},
              follows[c, known] || follows[c, known && And @@ DeleteCases[parts, q == _ | _ == q]]]]]]]]]];
      (* Whether every equation and assumption is seen to hold at a point. *)
      meetsAll[point_] := AllTrue[equal, With[{v = Quiet[N[(List @@ #) /. point, 40]]},
            AllTrue[v, NumericQ] && TrueQ[Max[Abs[v - First[v]]] <= 10^-20 (1 + Max[Abs[v]])]] &] &&
          AllTrue[other, TrueQ[Quiet[# /. point]] || TrueQ[Quiet[N[# /. point, 30]]] &];
      (* A name that the equations leave several values, as a square root has two signs: whether the formula gives another of them where
         it doesn't give the one drawn. It is then neither proved nor wrong. *)
      alsoFits[{point_, _, _}] := manyValued && ! rough && FreeQ[r, l] && With[{moved = r /. point},
        NumericQ[moved] && meetsAll[Append[DeleteCases[point, l -> _], l -> moved]]];
      wrongAt[failure_] := If[alsoFits[failure], answer["ONE_OF_SEVERAL"], answer["COUNTEREXAMPLE", shown[failure]]];
      (* One point: {agree, at, left, right}, or None where it doesn't meet the equations or has no value, or where one of the
         quantities "held" is not seen to be a number that isn't negative, whether it was drawn or follows from the equations. *)
      attempt[{choice_, branches_}, branch_, flipped_, turned_, held_] := Module[{drawn, given, values},
        If[IntersectingQ[nought, choice], Return[None, Module]];
        drawn = (# -> If[MemberQ[nought, #], 0, Rationalize[draw[#, flipped, turned], 1/100]]) & /@ Complement[atoms, choice];
        given = If[choice === {}, {}, Thread[choice -> ((choice /. branch) /. drawn /. C[_] -> 0)]];
        If[! AllTrue[Last /@ given, NumericQ], Return[None, Module]];
        values = N[Last /@ given, 30];
        If[! AllTrue[values, NumericQ] ||
            turned === {} && FreeQ[{equal, lhs, rhs, assumParts}, Complex] && ! AllTrue[values, TrueQ[Abs[Im[#]] < 10^-20] &],
          Return[None, Module]];
        tryAt[Join[drawn, given], held]];
      tryAt[point_, held_] := Module[{a, b, size},
        If[! AllTrue[N[held /. point, 30], TrueQ[Abs[Im[#]] < 10^-20 && Re[#] >= 0] &], Return[None, Module]];
        If[! meetsAll[point] || startFrom =!= None && ! TrueQ[inRange /. point], Return[None, Module]];
        {a, b} = Quiet@within[{atPoint[l, point], atPoint[r, point]}, 6, {None, None}];
        If[! AllTrue[Flatten[{a, b}], NumericQ] || Dimensions[a] =!= Dimensions[b],
          Return[If[FreeQ[{a, b}, Indeterminate | _DirectedInfinity], $Failed, None], Module]];
        size = Max[Abs[Flatten[{a, b}]]];
        {TrueQ[Max[Abs[Flatten[{a - b}]]] <= tolerated size] || TrueQ[Max[Abs[Flatten[{a - b}]]] == 0], point, a, b}];
      (* The quantities that may have either sign, and among them those whose sign or range nothing states. *)
      signable = Select[atoms, With[{said = # /. Thread[stands -> calls]}, FreeQ[{implied[said > 0], implied[said < 0]}, True | False]] &];
      (* A sum runs up to a whole number that isn't negative. *)
      If[startFrom =!= None, signable = Complement[signable, counted]];
      unstated = With[{bounded = varsOf[Cases[all, _Less | _LessEqual | _Greater | _GreaterEqual | _Inequality, {0, Infinity}]]},
        Select[signable, ! MemberQ[bounded, #] &]];
      (* {how many points agreed, the first that didn't or None}. The held quantities are kept from being negative, the turned ones
         take complex values, and the rest take either sign where they may have it. *)
      test[held_, turned_] := Module[{flips, agreed = 0, tries = 0, flipped, got, failure = None, several = {}},
        inner = 0;
        flips = Complement[signable, held, turned];
        within[
          While[solutions =!= {} && failure === None && Length[several] < 12 && (agreed < 8 || tries < 4 + 2 Length[flips]) && tries < 40 Length[solutions],
            tries++;
            flipped = Which[tries == 1, {}, tries <= 1 + Length[flips], {flips[[tries - 1]]},
              True, RandomSample[flips, RandomInteger[{0, Length[flips]}]]];
            With[{s = solutions[[Mod[tries - 1, Length[solutions]] + 1]]},
              Do[If[failure === None,
                  got = attempt[s, branch, flipped, turned, held];
                  Which[got === None || got === $Failed, Null,
                    First[got], agreed++; If[AllTrue[held /. got[[2]], TrueQ[Re[N[#]] > 0] &], inner++]; negatives = negatives || AnyTrue[signable /. got[[2]], TrueQ[Re[N[#]] < 0] &],
                    alsoFits[Rest[got]], AppendTo[several, Rest[got]],
                    True, failure = Rest[got]]],
                {branch, Last[s]}]]],
          10, Null];
        If[pieces =!= None && failure === None && ! TrueQ[within[
            Do[If[failure === None,
                got = tryAt[at, held];
                Which[got === None, Null, got === $Failed, missedOne = True,
                  First[got], agreed++; If[AllTrue[held /. got[[2]], TrueQ[Re[N[#]] > 0] &], inner++]; negatives = negatives || AnyTrue[signable /. got[[2]], TrueQ[Re[N[#]] < 0] &],
                  alsoFits[Rest[got]], AppendTo[several, Rest[got]],
                  True, failure = Rest[got]]],
              {at, If[turned === {}, pieces["points"], pieces["turned"]]}]; True, If[rough, 14, 5], False]], missedOne = True];
        {agreed, If[failure === None && several =!= {}, First[several], failure]}];
      (* The failing values, set out. *)
      shown[{point_, a_, b_}] := Module[{seen, out},
        at = Thread[(atoms /. Thread[stands -> calls]) -> Replace[atoms /. point, z_ /; FreeQ[z, _Real] && ! MatchQ[z, _Integer | _Rational | _Complex] :> N[z], {1}]];
        out = <|"at" -> StringRiffle[text /@ Select[at, ! FreeQ[{lhs, rhs}, First[#]] &], ", "], "leftValue" -> text[N[a]], "rightValue" -> text[N[b]]|>;
        (* Listed as code where every value is a symbol's own. *)
        If[calls === {} && ! solving && ! searching, bad = {point, {}, N[a], N[b]}; seen = evidence["Both sides at values that meet the equations"]];
        If[AssociationQ[seen] && seen =!= <||>, Join[out, seen], out]];
      (* Under a condition: proved where it can be, else said to have held at the values tried. *)
      conditional[failure_, conditions_] := Module[{proved, c},
        proved = If[tolerance =!= None, None, SelectFirst[conditions,
          Function[c0, With[{z = plain[zero], given = And @@ all && c0},
            TrueQ[Quiet@within[FullSimplify[z, given], 3, False]] || equal =!= {} && byCases[z, given] ||
              With[{v = varsOf[{given, z}]}, TrueQ[Quiet@within[Resolve[ForAll[v, given, z]], 3, False]]]]], None]];
        c = If[proved === None, First[conditions], proved] /. Thread[stands -> calls];
        lacking = c;
        answer["CONDITIONAL", Join[shown[failure], <|"condition" -> text[c], "conditionTeX" -> tex[c], "conditionProved" -> (proved =!= None)|>]]];
      (* The fewest quantities of unstated sign that, kept from being negative, leave the step holding: added from where it fails,
         then dropped again where it holds without them, those that the right side doesn't name first. *)
      signs[failure_] := Module[{held = holding, last = failure, result, blamed, without, strict},
        While[True,
          blamed = Select[Complement[unstated, held], With[{v = N[# /. First[last], 30]}, ! TrueQ[Abs[Im[v]] < 10^-20 && Re[v] >= 0]] &];
          If[blamed === {}, Return[wrongAt[last], Module]];
          held = Join[held, blamed];
          result = test[held, {}];
          If[Last[result] === None, Break[]];
          last = Last[result]];
        (* Where no values at all have those signs, or only some with zeros among them, the step doesn't hold with them. Too few to
           tell by leaves it open. *)
        If[inner == 0, Return[wrongAt[failure], Module]];
        If[First[result] < 4, Return[answer["INCONCLUSIVE"], Module]];
        Do[
          If[Length[held] > 1 && holding === {},
            without = test[DeleteCases[held, q], {}];
            If[Last[without] === None && First[without] >= 4 && inner > 0, held = DeleteCases[held, q]]],
          {q, SortBy[held, Boole[! FreeQ[plain[numR], #]] &]}];
        held = SortBy[held, {Boole[FreeQ[plain[numR], #]] &, ToString}];
        (* Zero is allowed only where the step is seen to hold at it. *)
        strict = Select[held, ! holdsAt[{#}, held] &];
        If[strict === {} && Length[held] > 1 && ! holdsAt[held, held], strict = held];
        conditional[failure, DeleteDuplicates@{And @@ (If[MemberQ[strict, #], # > 0, # >= 0] & /@ held), And @@ (# > 0 & /@ held)}]];
      (* Whether the step is seen to hold where these are zero, and never seen to fail there. *)
      holdsAt[zeros_, held_] := Module[{seen},
        nought = zeros;
        seen = Quiet@within[Flatten[Table[Replace[attempt[s, branch, {}, {}, held], {None | $Failed -> Nothing, got_ :> First[got]}], {s, solutions}, {branch, Last[s]}, {12}]], 6, {}];
        nought = {};
        Count[seen, True] >= 2 && FreeQ[seen, False]];
      (* A failure with every unstated sign positive is the step's own. *)
      result = test[unstated, {}];
      If[Last[result] =!= None, Return[wrongAt[Last[result]], Module]];
      If[startFrom =!= None, Return[signs[startFrom], Module]];
      result = test[{}, {}];
      If[Last[result] =!= None, Return[signs[Last[result]], Module]];
      count = First[result];
      (* Complex values for what has no domain stated: a mismatch there means that it is taken to be real. *)
      open2 = Select[unstated, ! MemberQ[ints, #] && ! TrueQ[implied[Element[# /. Thread[stands -> calls], Reals]]] &];
      If[open2 =!= {},
        result = test[{}, open2];
        If[Last[result] =!= None,
          Return[If[count == 0, wrongAt[Last[result]],
            conditional[Last[result], {And @@ (Element[#, Reals] & /@ open2)}]], Module]];
        count += First[result]];
      If[tolerance === None && ! rough && byCases[plain[zero], And @@ all], decided = ""; Return[proved[], Module]];
      (* Where Solve may have left solutions out, agreement shows nothing. *)
      If[(complete || pieces =!= None && pieces["all"]) && ! missedOne && count > 0,
        answer["NUMERIC_OK", <|"points" -> count, "only" -> If[! negatives && AnyTrue[signable, Function[v, (* What the equations keep from being negative was not left out. *)
          NoneTrue[solutions, MemberQ[First[#], v] && With[{given = And @@ other}, AllTrue[v /. Last[#], TrueQ[Quiet@within[Simplify[# >= 0, given], 1, False]] &]] &]]], "positive", ""]|>],
        answer["INCONCLUSIVE"]]];
    (* For a step that fails for some signs: the fewest that nothing states and that leave it holding, so that a condition is named
       only where it is seen to work. A step solved for a name has the name as one of the quantities. None where there is no such
       condition: the step fails for positive values too, or at values that a stated sign or range allows. *)
    bySigns[] := Module[{kept = {lhs, numL, zero, decided, listed, bad}, out, seen = <||>, breaks = False, failed},
      If[tolerance =!= None || ListQ[lhs] || ListQ[rhs], Return[None, Module]];
      If[solving, lhs = name; numL = name; zero = And @@ Thread[Flatten[{name - rhs}] == 0], startFrom = bad[[{1, 3, 4}]]];
      (* A failure that turns up under the condition, as at large values, adds the signs that it lacks. *)
      Do[
        searching = True;
        out = underEquations[];
        searching = False; startFrom = None;
        {lhs, numL, zero, decided, listed, bad} = kept;
        If[out["tag"] =!= "CONDITIONAL", Break[]];
        breaks = ! TrueQ[Quiet[lacking /. bad[[1]]]];
        If[solving || out["conditionProved"], Break[]];
        failed = heldFar[lacking];
        bad = Last[kept];
        If[failed === None, Break[]];
        out = <|"tag" -> "INCONCLUSIVE"|>;
        If[failed === $Failed, Break[]];
        holding = varsOf[lacking]; startFrom = failed,
        {4}];
      holding = {}; startFrom = None;
      If[out["tag"] =!= "CONDITIONAL" || ! solving && ! breaks, Return[None, Module]];
      If[out["conditionProved"], conditionProof[lacking]];
      If[breaks, seen = evidence["Both sides at test values without that condition"]];
      answer["CONDITIONAL", Join[KeyTake[out, {"at", "leftValue", "rightValue", "condition", "conditionTeX", "conditionProved"}], seen]]];
    (* A failure that turns up under a condition on signs, None where there is none, or $Failed where nothing could be tried. *)
    heldFar[condition_] := Module[{some},
      bad = None;
      underSign = condition;
      some = sample[Complement[Join[open, signed], varsOf[condition]], {}];
      underSign = True;
      Which[bad =!= None, bad[[{1, 3, 4}]], some > 0, None, True, $Failed]];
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
    particular[] := Module[{unknown, calls, arity, slots, shapes, put, names, l, r, parts, about, at, met, got = None},
      unknown = {(Derivative[__][f_][args__]) :> {f, Length[{args}]}, (f_[args__] /; (Head[f] === symHead || Head[f] === Subscript) && ! isName[f[args]] && ! NameQ["System`" <> ToString[f]]) :> {f, Length[{args}]}};
      calls = DeleteDuplicates@Quiet@Join[Cases[{lhs, rhs, assumParts}, unknown[[1]], {0, Infinity}], Cases[{lhs, rhs, assumParts}, unknown[[2]], {0, Infinity}]];
      If[calls === {} || ! DuplicateFreeQ[calls[[All, 1]]] || Length[calls] > 12 || Max[calls[[All, 2]]] > 5 ||
        ! FreeQ[{lhs, rhs, assumParts}, HoldPattern[Integrate[_, ranges__]] /; ! MatchQ[{ranges}, {{_, _, _} ..}] || ! FreeQ[{ranges}, DirectedInfinity]] ||
        ! FreeQ[{lhs, rhs, assumParts}, _Sum | _Product | _Limit | _DSolve | $Failed | _Grad | _Div | _Curl | _Laplacian], Return[None, Module]];
      names = {\[FormalX], \[FormalY], \[FormalZ], \[FormalU], \[FormalV]};
      shapes = {
        Function[{v, j}, 1 + j + Sum[(i + j) v[[i]]^2, {i, Length[v]}] + Sum[v[[i]] v[[i + 1]], {i, Length[v] - 1}]],
        Function[{v, j}, Exp[-Sum[(i + j) v[[i]]^2, {i, Length[v]}]/4 + v[[1]]/(j + 1)]],
        Function[{v, j}, Sum[(-1)^(i + j) i v[[i]]^3 + (j + 1) v[[i]], {i, Length[v]}] + Times @@ v]};
      Do[If[got === None,
          put = MapIndexed[Function[{call, place}, call[[1]] -> Function @@ {Take[names, call[[2]]], shape[Take[names, call[[2]]], First[place]]}], calls];
          {l, r, parts} = Quiet[{lhs, rhs, assumParts} /. put];
          about = Pick[parts, ! FreeQ[#, Alternatives @@ calls[[All, 1]]] & /@ assumParts];
          at = Table[(# -> Rationalize[draw[#, {}, {}], 1/10]) & /@ DeleteDuplicates@Join[vars, varsOf[{l, r}]], {40}];
          at = Select[at, allowedQ[#] && FreeQ[#, _ -> 0] &, 6];
          met = Length[at] >= 3 && AllTrue[at, Function[a, AllTrue[about, TrueQ[Quiet[# /. a]] &]]];
          If[met, Do[If[got === None,
              With[{ev = Quiet[{N[l /. a, 30], N[r /. a, 30]}]},
                If[AllTrue[Flatten[ev], NumericQ] && Dimensions[First[ev]] === Dimensions[Last[ev]] &&
                    TrueQ[Max[Abs[Flatten[{First[ev] - Last[ev]}]]] > 10^-9 Max[Abs[Flatten[ev]]]],
                  got = <|"pair" -> ev, "at" -> StringRiffle[text /@ Select[a, MemberQ[varsOf[{l, r}], First[#]] &], ", "], "leftValue" -> text[N[First[ev]]], "rightValue" -> text[N[Last[ev]]],
                    "withTeX" -> (StringReplace[tex[(First[#] @@ #[[2, 1]] == #[[2, 2]]) /. Thread[names -> {"x", "y", "z", "u", "v"}]], "\\text{" ~~ c : LetterCharacter ~~ "}" :> c] & /@ Select[put, ! FreeQ[{lhs, rhs}, First[#]] &]),
                    "namesTeX" -> (tex[First[#]] & /@ Select[put, ! FreeQ[{lhs, rhs}, First[#]] &])|>]]], {a, at}]]],
        {shape, shapes}];
      got];
    (* Not negative, or positive where the sides aren't seen to agree at zero. *)
    holdsIfZero[names_] := AllTrue[names, Function[v, AnyTrue[Range[16], With[{at = (# -> If[# === v, 0, draw[#, If[MemberQ[own, #] || RandomInteger[1] == 0, {}, {#}], {}]]) & /@ vars},
      allowedQ[at] && With[{got = Quiet[compare[at]]}, got =!= None && TrueQ[First[got]]]] &]]];
    under[conds_] := With[{proved = SelectFirst[conds, TrueQ[Quiet@within[FullSimplify[zero, assum && #], 2, False]] &, None]},
      With[{shown = If[proved === None, Last[conds], proved]},
        lacking = shown;
        <|"condition" -> text[shown], "conditionTeX" -> tex[shown], "conditionProved" -> (proved =!= None)|>]];
    (* Numbers can't be put in for the terms of a sum or for a function under an integral. The sums were written out instead, and an
       integral is tried with particular functions. *)
    If[unnamed && ! FreeQ[{numL, numR}, (areaOf | sumOf | productOf)[b_, ___] /; ! FreeQ[b, e_ /; unknownQ[e] || isIndexed[e]]],
      If[AssociationQ[ruled] && KeyExistsQ[ruled, "differs"],
        (* The paper may know more of them than was said, as that they add up to 1. *)
        Return[answer["NOT_FOR_ALL", <|"judged" -> True, "pair" -> ruled["differs"][[{2, 3}]], "at" -> StringRiffle[text /@ ruled["differs"][[1]], ", "], "leftValue" -> text[N[ruled["differs"][[2]]]],
          "rightValue" -> text[N[ruled["differs"][[3]]]], "withTeX" -> {},
          "namesTeX" -> (tex /@ DeleteDuplicates@Join[Cases[ruled["differs"][[1]], (c_?unknownQ -> _) :> Head[c]], Cases[ruled["differs"][[1]], (c_ -> _) /; isIndexed[c] :> First[Cases[atoms, Verbatim[RuleDelayed][Subscript[base_, _], h_[_]] /; h === Head[c] :> base]]]])|>], Module]];
      (* The terms were drawn with either sign, but not from every part of a condition with cases. *)
      If[AssociationQ[ruled] && KeyExistsQ[ruled, "agrees"] && partsOf[assumParts, own, ints, open, farValues, rough] === None, Return[answer["NUMERIC_OK", <|"points" -> ruled["agrees"], "only" -> ruled["only"], "domainKind" -> "terms",
        "sizesTeX" -> (StringRiffle[Function[r, tex[HoldForm[a == b] /. {a -> First[r], b -> Last[r]}]] /@ #, ", "] & /@ ruled["sizes"])|>], Module]];
      Return[With[{seen = If[simp === False, None, within[particular[], 6, None]]}, If[AssociationQ[seen], answer["NOT_FOR_ALL", seen], answer["INCONCLUSIVE"]]], Module]];
    If[premised && (! solving || manyValued), Return[underEquations[], Module]];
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
    If[bad =!= None && premised && solving, With[{under = bySigns[]}, If[under =!= None, Return[under, Module]]]];
    If[bad =!= None, Return[answer["COUNTEREXAMPLE", Join[point[], diagnose[], evidence["Both sides at test values where they differ"]]], Module]];
    (* 2. Both signs, for symbols stated to be real: a mismatch there breaks what the step claims. *)
    If[signed =!= {}, okSigned = sample[signed, {}]];
    If[bad =!= None && (premised && solving || equationIn === Hold[] && okPos > 0), With[{seen = bySigns[]}, If[seen =!= None, Return[seen, Module]]]];
    If[bad =!= None, Return[answer["COUNTEREXAMPLE",
      Join[point[], diagnose[], evidence["Both sides at test values where they differ"], If[okPos == 0, <||>, under[Join[If[holdsIfZero[bad[[2]]], {And @@ (# >= 0 & /@ bad[[2]])}, {}], {And @@ (# > 0 & /@ bad[[2]])}]]]]], Module]];
    (* 3. Negative, then complex values for symbols with no domain stated: a mismatch means that an assumption is missing. *)
    If[open =!= {}, okReal = sample[Join[open, signed], {}]];
    If[bad =!= None && (premised && solving || equationIn === Hold[] && okPos > 0), With[{seen = bySigns[]}, If[seen =!= None, Return[seen, Module]]]];
    If[bad =!= None, Return[If[okPos + okSigned == 0, answer["COUNTEREXAMPLE", Join[point[], evidence["Both sides at test values where they differ"]]],
      With[{blamed = Replace[Select[bad[[2]], MemberQ[open, #] &], {} -> bad[[2]]]},
        answer["CONDITIONAL", qualified[under[Join[If[holdsIfZero[blamed], {And @@ (# >= 0 & /@ blamed)}, {}], {And @@ (# > 0 & /@ blamed)}]]]]]], Module]];
    If[open =!= {}, okComplex = sample[signed, open]];
    If[bad =!= None, Return[If[okPos + okSigned + okReal == 0, answer["COUNTEREXAMPLE", Join[point[], evidence["Both sides at test values where they differ"]]],
      answer["CONDITIONAL", qualified[under[{And @@ (Element[#, Reals] & /@ open)}]]]], Module]];
    (* 4. Every part of what the conditions allow. Off the real line only where the symbols may be complex. *)
    tryParts[];
    If[bad =!= None,
      If[premised && solving || equationIn === Hold[] && okPos + okParts > 0, With[{seen = bySigns[]}, If[seen =!= None, Return[seen, Module]]]];
      Return[answer["COUNTEREXAMPLE", Join[point[], diagnose[], evidence["Both sides at test values where they differ"]]], Module]];
    result = okPos + okSigned + okReal + okComplex;
    If[parted =!= None && open =!= {},
      within[Do[If[bad === None, With[{got = compare[at]}, Which[got === None, Null, First[got], okTurned++, True, bad = {at /. (s_ -> z_) :> (s -> N[z]), {}, got[[2]], got[[3]]}]]],
        {at, parted["turned"]}], If[rough, 8, 4], Null];
      If[bad =!= None, Return[If[result + okParts == 0, answer["COUNTEREXAMPLE", Join[point[], evidence["Both sides at test values where they differ"]]],
        answer["CONDITIONAL", qualified[under[{And @@ (Element[#, Reals] & /@ open)}]]]], Module]]];
    (* Real values alone are no test where nothing says that the symbols are real. *)
    If[parted =!= None, result = If[partsMissed || result == 0 && open =!= {} && okTurned == 0, 0, result + okParts + okTurned]];
    (* Functions known only by name, as u in Laplacian[u[x, y], {x, y}]: particular ones are put in that meet every assumption. Sides
       that then differ show that the step isn't true of every such function, though the paper may know more of it than was said. *)
    If[result == 0 && simp =!= False && ! rough && equationIn === Hold[],
      With[{seen = within[particular[], 6, None]}, If[AssociationQ[seen], Return[answer["NOT_FOR_ALL", seen], Module]]]];
    Which[
      simp === False && ! premised, refuted[],
      simp === False, answer["INCONCLUSIVE"],
      result > 0, answer["NUMERIC_OK", <|"points" -> result, "only" -> Which[
        ! partsNegative && ((signed =!= {} && okSigned == 0) || (open =!= {} && okReal == 0)), "positive",
        open =!= {} && okComplex + okTurned == 0, "real", True, ""]|>],
      True, answer["INCONCLUSIVE"]]];

  (* The definitions and assumptions as Wolfram reads them, set as maths, so that what is listed is what was used. *)
  shownDef[HoldComplete[s_ :> Function[{args___}, body_]]] := TeXForm[HoldForm[s[args] == body]];
  shownDef[HoldComplete[s_ :> value_]] := TeXForm[HoldForm[s == value]];
  arranged[all_] := Replace[all,
    {{Hold[a_ == b_], None} :> {Hold[a, b], None}, {Hold[a_ == b_], None, equations_} :> {Hold[a, b], None, equations, True},
      {stated : Hold[_], None, equations_} :> {stated, None, equations, True}}, {1}];
  (* First with the distributions put in, then as any average is checked. That draws values which don't follow the distributions,
     so what it finds to differ shows nothing. *)
  byLaws[plain_, put_] := Module[{got, asked},
    got = byLaws1[plain, put];
    (* A sum that an assumption speaks of was not tried against it, so a failure shows nothing. Where the sums were written out, it was. *)
    If[(lostParts =!= {} || ! TrueQ[got["judged"]] && sumParts =!= {}) && MemberQ[{"COUNTEREXAMPLE", "FALSE", "CONDITIONAL", "FAILS_AT", "NOT_FOR_ALL"}, got["tag"]],
      With[{near = Select[Join[HoldForm @@@ lostParts, If[TrueQ[got["judged"]], {}, sumParts]], IntersectingQ[lettersOf[#], lettersOf[plain //. List @@ rules]] &]},
        If[near =!= {}, got = Join[KeyDrop[got, {"at", "leftValue", "rightValue", "relation"}], <|"tag" -> "UNREAD_ASSUMPTIONS", "decided" -> "", "evidence" -> {}, "unreadTeX" -> tex /@ Take[near, UpTo[2]]|>]]]];
    KeyDrop[got, "judged"]];
  lettersOf[x_] := DeleteDuplicates@Cases[{x}, s_ /; Head[Unevaluated[s]] === symHead && ! NameQ["System`" <> ToString[Unevaluated[s]]], {0, Infinity}, Heads -> True];
  byLaws1[plain_, put_] := Module[{got, asked},
    asked = laws =!= {} && ! FreeQ[plain //. List @@ defs, Alternatives @@ If[FreeQ[plain, avgOf], Cases[laws, {x_, __, False} :> x], laws[[All, 1]]]];
    If[! asked, Return[checkOne @@ plain, Module]];
    If[put =!= plain && FreeQ[put, avgOf],
      got = checkOne @@ put;
      If[MemberQ[{"VERIFIED", "NUMERIC_OK", "BY_DEFINITION", "BY_ASSUMPTION", "COUNTEREXAMPLE", "FALSE", "CONDITIONAL", "HOLDS_IF", "FAILS_AT", "CONTRADICTORY"}, got["tag"]],
        Return[Join[got, <|"readLeft" -> tex[HoldForm @@ plain[[1, {1}]]], "readRight" -> If[Length[plain[[1]]] == 2, tex[HoldForm @@ plain[[1, {2}]]], ""]|>], Module]]];
    got = checkOne @@ plain;
    If[MemberQ[{"VERIFIED", "NUMERIC_OK", "BY_DEFINITION", "BY_ASSUMPTION", "CONTRADICTORY", "CIRCULAR", "OUT_OF_TIME", "SAME_TEXT"}, got["tag"]], got,
      Join[KeyDrop[got, {"point", "left", "right"}], <|"tag" -> "UNREAD_ASSUMPTIONS", "evidence" -> {}, "unreadTeX" -> tex /@ Take[lawSaid, UpTo[2]]|>]]];
  (* Each step on its own: one that breaks off or runs on leaves only itself open. A few seconds are kept for each that is still to
     come. Running too deep ends everything up to the nearest Catch. *)
  endAt = stopAt;
  unmade[tag_, plain_, from_] := <|"tag" -> tag, "statement" -> "", "decided" -> "", "asWritten" -> False, "evaluated" -> "", "evaluatedResult" -> "", "evidence" -> {},
    "readLeft" -> tex[HoldForm @@ plain[[1, {1}]]], "readRight" -> If[Length[plain[[1]]] == 2, tex[HoldForm @@ plain[[1, {2}]]], ""], "usedLeft" -> "", "usedRight" -> "",
    "givenTeX" -> If[Length[plain] > 2, Table[tex[Extract[plain[[3]], i, HoldForm]], {i, Length[plain[[3]]]}], {}], "solvedTeX" -> "", "workedTeX" -> "", "seconds" -> Round[AbsoluteTime[] - from, 0.01]|>;
  (* The step at a few small sizes. *)
  sized[plain_] := If[! MatchQ[plain, {Hold[_, _], None} | {Hold[_, _], None, Hold[]}] || circular || lostParts =!= {}, None, With[{full = Nest[# /. rules &, exact[plain[[1]]], Length[rules]] /. matPredBack},
    If[! FreeQ[full, avgOf] || laws =!= {}, None,
      Quiet@within[quodSmall[full, With[{put = Nest[# /. rules &, exact[given], Length[rules]] /. matPredBack}, Table[Extract[put, {i}, Hold], {i, Length[put]}]], 12], 13, None]]]];
  byOrder[lhs_, rhs_, answer_] := Module[{gap = Quiet@within[lhs - rhs, 8, $Aborted], terms, left, first, points, seen},
    If[! MatchQ[gap, SeriesData[_, _, _List, _, _, _]] || AnyTrue[{lhs, rhs}, ! FreeQ[#, SeriesData] && Head[#] =!= SeriesData &],
      Return[answer["ERROR", <|"reason" -> "Wolfram could not expand both sides in one series, so the order of the remainder was not tested."|>], Module]];
    terms = Quiet@within[FullSimplify[gap[[3]], assum], 6, gap[[3]]];
    left = DeleteCases[Transpose[{Range[Length[terms]] - 1 + gap[[4]], terms}], {_, _?(TrueQ[# == 0] &)}];
    If[left === {}, Return[answer[If[assumState === "fine", "VERIFIED", "UNSURE_ASSUMPTIONS"]], Module]];
    first = First[left];
    (* The first term that is left has to be seen to be other than zero, at values that the conditions allow. *)
    points = Quiet@within[FindInstance[(assum /. True -> True) && first[[2]] != 0, varsOf[{first[[2]], assumParts}]], 4, {}];
    seen = Which[NumericQ[first[[2]]] && TrueQ[N[Abs[first[[2]]], 20] > 10^-15], <||>, MatchQ[points, {{__Rule}, ___}] && NumericQ[first[[2]] /. First[points]], First[points], True, None];
    If[seen === None || ! FreeQ[first[[2]], _?unknownQ], Return[answer[If[seen === None, "INCONCLUSIVE", "ERROR"], <|"reason" -> "The sides differ in a term below the remainder, but it has functions in it that the context does not give."|>], Module]];
    With[{term = first[[2]] (gap[[1]] - gap[[2]])^(first[[1]]/gap[[6]]), order = (gap[[1]] - gap[[2]])^(gap[[5]]/gap[[6]])},
      answer["COUNTEREXAMPLE", <|"relation" -> "order", "at" -> "", "leftValue" -> "", "rightValue" -> "", "termTeX" -> tex[term], "orderTeX" -> tex[order]|>]]];
  (* The step in concrete examples, where it speaks of vectors or matrices known only by name. With equations, those are met too. *)
  worldOf[plain_] := If[! MatchQ[plain, {_Hold, None, ___}] || circular || lostParts =!= {} || laws =!= {}, None, Module[{full, facts, ready},
    ready[h_Hold] := Nest[# /. rules &, exact[h], Length[rules]] //. {HoldPattern[applied[And][Thread[x_]]] :> x, HoldPattern[applied[And][x_]] :> x, HoldPattern[Thread[(h1 : Equal | Less | LessEqual | Greater | GreaterEqual)[x_, y_]]] :> h1[x, y]} //. {patient[h1_][x__] :> h1[x], applied[h1_][x_] :> Apply[h1, x], mapped[h1_][x_] :> Map[h1, x]} /. quodMatProp -> quodHas;
    full = ready[plain[[1]]];
    If[! FreeQ[full, avgOf], Return[None, Module]];
    facts = ready[If[Length[plain] > 2, Join[given, plain[[3]]], given]];
    facts = DeleteCases[Table[Extract[facts, {i}, Hold], {i, Length[facts]}], h_ /; ! FreeQ[h, avgHeads]];
    Quiet@within[quodWorlds[full, facts, 12], 13, None]]];
  (* A claim about whole vectors, and sums, limits and derivatives with them in it, are soon seen in an example, where a proof is slow and
     seldom found. *)
  (* Averages of averages, and of the members of a sample. *)
  outcomesOf[plain_] := If[! MatchQ[plain, {Hold[_, _], None} | {Hold[_, _], None, Hold[]}] || circular || lostParts =!= {} || laws =!= {} || densities =!= {}, None, Module[{full, random, facts},
    full = Nest[# /. rules &, exact[plain[[1]]], Length[rules]];
    random = DeleteDuplicates[If[Length[#] == 1 && Head[Head[#]] === symHead, Head[#], #] & /@ Join[Flatten@Cases[avgParts, RandomQuantity[x__] :> {x}, {0, Infinity}], Flatten@Cases[avgParts, Independent[x__] :> {x}, {0, Infinity}]]];
    If[FreeQ[full, avgOf] || FreeQ[full, Conditioned] && NoneTrue[random, ! FreeQ[full, #[_]] &], Return[None, Module]];
    facts = Nest[# /. rules &, exact[given], Length[rules]];
    Quiet@within[quodOutcomes[full, Table[Extract[facts, {i}, Hold], {i, Length[facts]}], random, avgOf, 6], 7, None]]];
  asOutcomes[seen_] := With[{names = tex /@ seen["sample"], shown = Function[x, StringReplace[text[N[x]], RegularExpression["(\\d)\\.(?!\\d)"] -> "$1"]]}, Which[
    KeyExistsQ[seen, "differs"] && seen["unread"] =!= {}, <|"tag" -> "UNREAD_ASSUMPTIONS", "unreadTeX" -> tex /@ Take[HoldForm @@@ seen["unread"], UpTo[2]]|>,
    KeyExistsQ[seen, "differs"], <|"tag" -> "COUNTEREXAMPLE", "at" -> "", "leftValue" -> shown[seen["differs"][[1]]], "rightValue" -> shown[seen["differs"][[2]]]|>,
    (* That they all follow one distribution is never said by being independent. *)
    names =!= {}, <|"tag" -> "SAMPLE", "namesTeX" -> names, "apart" -> (seen["apart"] =!= {}), "points" -> seen["agrees"]|>,
    True, <|"tag" -> "NUMERIC_OK", "points" -> seen["agrees"], "only" -> "", "domainKind" -> "averages"|>]];
  byWorld[plain_] := ! FreeQ[plain, MaxValue | MinValue | ArgMax | ArgMin] || With[{full = Nest[# /. rules &, exact[plain[[1]]], Length[rules]], shaped = DeleteDuplicates@Flatten@Cases[matAssumParts, HoldPattern[Element[x_, _Matrices | _Vectors]] :> If[MemberQ[{Alternatives, List}, Head[x]], List @@ x, {x}], {0, Infinity}]},
    (shaped === {} && ! FreeQ[full, Dot] || shaped =!= {} && ! FreeQ[full, Alternatives @@ shaped]) && (! FreeQ[full, _Sum | _Limit | _Grad | _D] || Length[full] == 1 && ! FreeQ[full, applied | Thread])];
  asWorld[seen_] := Join[<|"byExample" -> True, "readAsTeX" -> Table[tex /@ Cases[Lookup[seen, "guessed", {}], {x_, kind, __} :> x], {kind, {"matrix", "vector"}}]|>, asWorld1[seen]];
  asWorld1[seen_] := Which[
    KeyExistsQ[seen, "layout"], <|"tag" -> "ERROR", "reason" -> "Each side is the transpose of the other. Which one is right depends on how a derivative by a vector or a matrix is laid out, and the context does not say that."|>,
    KeyExistsQ[seen, "differs"] && seen["unread"] =!= {}, <|"tag" -> "UNREAD_ASSUMPTIONS", "unreadTeX" -> tex /@ Take[HoldForm @@@ seen["unread"], UpTo[2]]|>,
    KeyExistsQ[seen, "differs"], With[{shown = Function[x, If[ListQ[x], text[Map[N[Round[#, 1/10000]] &, x, {ArrayDepth[x]}]], StringReplace[text[If[NumericQ[x], N[Round[x, 10^-6]], x]], RegularExpression["(\\d)\\.(?!\\d)"] -> "$1"]]]},
      <|"tag" -> If[seen["heads"] === {}, "COUNTEREXAMPLE", "NOT_FOR_ALL"], "pair" -> seen["differs"][[{2, 3}]], "namesTeX" -> tex /@ seen["heads"], "withTeX" -> {}, "relation" -> If[seen["claim"], "claim", ""], "at" -> StringRiffle[Function[one, text[First[one]] <> " = " <> shown[Last[one]]] /@ Take[Select[seen["differs"][[1]], ! ListQ[Last[#]] || Length[Flatten[Last[#]]] <= 9 &], UpTo[5]], ", "],
        "leftValue" -> If[seen["claim"], "", shown[seen["differs"][[2]]]], "rightValue" -> If[seen["claim"], "", shown[seen["differs"][[3]]]]|>],
    True, <|"tag" -> "NUMERIC_OK", "points" -> seen["agrees"], "only" -> "", "domainKind" -> "examples", "unsettled" -> seen["unsettled"],
      "sizesTeX" -> DeleteCases[StringRiffle[Function[one, tex[HoldForm[a == b] /. {a -> First[one], b -> Last[one]}]] /@ #, ", "] & /@ seen["sizes"], ""]|>];
  (* A relation that is given for a side of the step, as |psi|^2 == ..., counts with it. *)
  bySize[plain_] := With[{full = With[{side = Nest[# /. rules &, exact[plain[[1]]], Length[rules]]}, {side, Cases[exact[given], Equal[a_, b_] /; ! AtomQ[Unevaluated[a]] && ! FreeQ[side, HoldPattern[a]] :> Hold[b], {1}]}]},
    AnyTrue[Cases[full, (Sum | Product)[_, ranges__] :> Hold[ranges], {0, Infinity}], Function[ranges, AnyTrue[Cases[ranges, {v_, __} :> v, {1}], Function[v, ! FreeQ[Cases[ranges, {_, more__} :> Hold[more], {1}], v]]]]] ||
      ! FreeQ[full, HoldPattern[Table[_, {_, ends__} | {ends__}]] /; ! FreeQ[Hold[ends], x_ /; Head[Unevaluated[x]] === symHead && ! NumericQ[x]]]];
  differing[early_] := With[{point = early["differs"][[1]], shown = Function[x, If[ListQ[x], "a " <> StringRiffle[ToString /@ Dimensions[x], "×"] <> " matrix", StringReplace[text[N[x]], RegularExpression["(\\d)\\.(?!\\d)"] -> "$1"]]],
      free = DeleteDuplicates@Join[Cases[early["differs"][[1]], (c_?unknownQ -> _) :> Head[c]], Cases[early["differs"][[1]], (c_ -> _) /; isIndexed[c] :> First[Cases[atoms, Verbatim[RuleDelayed][Subscript[base_, _], h_[_]] /; h === Head[c] :> base]]], early["matrices"]]},
    Join[<|"pair" -> early["differs"][[{2, 3}]], "at" -> StringRiffle[text /@ point, ", "], "leftValue" -> shown[early["differs"][[2]]], "rightValue" -> shown[early["differs"][[3]]]|>,
      If[free === {}, <|"tag" -> "COUNTEREXAMPLE"|>, <|"tag" -> "NOT_FOR_ALL", "withTeX" -> {}, "namesTeX" -> tex /@ free|>]]];
  (* The rules that a single equation comes to: a name, or a derivative such as that by the time, equal to an expression without it. None
     where the equations may say more than that. *)
  freedOf[parts_] := Module[{equal = Select[parts, ! FreeQ[#, Equal] &], f, var, gap},
    If[equal === {}, Return[{}, Module]];
    If[Length[equal] > 1 || ! MatchQ[equal, {_Equal}] || Length[First[equal]] != 2, Return[None, Module]];
    With[{left = First[First[equal]], right = Last[First[equal]]}, Which[
      Head[left] === symHead && FreeQ[right, left] && FreeQ[DeleteCases[parts, First[equal]], left], {left -> right},
      MatchQ[left, Derivative[__][_][__]],
        (* One derivative in one variable, with no other by that variable anywhere: the function may start from any shape. *)
        f = left[[0, 1]]; var = Flatten[Position[List @@ left[[0, 0]], _?Positive]];
        If[Length[var] == 1 && Total[List @@ left[[0, 0]]] == 1 && Head[left[[First[var]]]] === symHead && FreeQ[right, Derivative[orders__][f] /; {orders}[[First[var]]] > 0] && FreeQ[right, Integrate | Sum | Limit] &&
            FreeQ[DeleteCases[parts, First[equal]], Derivative[__][f]], {left -> right}, None],
      True, None]]];
  scaled[parts_, by_] := Replace[parts, Hold[x_, y_] :> Hold[x, by y], {1}];
  (* Two sides that differ by one and the same number, such as 2, are equal only where both are zero. So the step is wrong whatever its
     unnamed functions or terms are, and need not be left open for them. The number is read off the sides, or off their values in an
     example, and counts only if the step then passes with it. A number of size 1 does not count: papers do write a == -a, to show by a
     symmetry that a is zero. *)
  factorOf[number_, plain_, put_, got_] := Module[{pair = Lookup[got, "pair", None], full, a, b, ratio = None, near, mended},
    If[! MatchQ[plain, {Hold[_, _], None} | {Hold[_, _], None, Hold[]}] || AbsoluteTime[] > endAt - 3 || circular || lostParts =!= {} || sumParts =!= {}, Return[None, Module]];
    If[pair =!= None,
      {a, b} = N[Flatten[{#}], 20] & /@ pair;
      If[Length[a] =!= Length[b] || ! AllTrue[Join[a, b], NumericQ], Return[None, Module]];
      near = SelectFirst[Range[Length[a]], Abs[a[[#]]] > 10^-9 && Abs[b[[#]]] > 10^-9 &, None];
      If[near === None, Return[None, Module]];
      near = a[[near]]/b[[near]];
      If[Max[Abs[a - near b]] > 10^-9 Max[Abs[a]], Return[None, Module]];
      ratio = SelectFirst[Table[unit Rationalize[near/unit, 10^-8], {unit, {1, Pi, 1/Pi, Sqrt[2], Sqrt[Pi], I}}], MatchQ[#/(# /. _Rational | _Integer -> 1), _] && Abs[N[#, 20] - near] <= 10^-8 Abs[near] &&
        AllTrue[Cases[{#}, q : _Rational | _Integer :> Max[Abs[Numerator[q]], Denominator[q]], {0, Infinity}], # <= 64 &] &, None],
      (* Read off the sides themselves, where nothing says that they might be zero. *)
      full = Nest[# /. rules &, exact[plain[[1]]], Length[rules]];
      If[! FreeQ[full, avgOf | Limit | Series | O] || matAssumParts =!= {} || assumState =!= "fine" && ! MatchQ[Cases[assumParts, _Equal], {_}], Return[None, Module]];
      ratio = Quiet@within[Module[{one = Flatten[{ReleaseHold[full[[{1}]]]}], two = Flatten[{ReleaseHold[full[[{2}]]]}], all, freed = freedOf[assumParts]},
        (* An equation might make both sides zero. Where it only says what one quantity is, that is put in, and leaves the rest free. *)
        If[freed === None, Return[None, Module]];
        (* Matrices written out by their entries are multiplied by now. Any that are left are only names, and are not divided. *)
        If[! FreeQ[{one, two}, Alternatives @@ matrixHeadsAll], Return[None, Module]];
        {one, two} = {one, two} /. freed;
        If[freed =!= {} && ! FreeQ[{one, two}, Alternatives @@ freed[[All, 1]]], Return[None, Module]];
        (* Another derivative by the same variable, or a value at another time, is settled by the equation as well. *)
        If[MatchQ[freed, {_[Derivative[__][_][__], _]}], With[{f = freed[[1, 1, 0, 1]], at = List @@ freed[[1, 1]], place = First@FirstPosition[List @@ freed[[1, 1, 0, 0]], _?Positive]},
          If[! FreeQ[{one, two}, Derivative[orders__][f] /; {orders}[[place]] > 0] || ! FreeQ[{one, two}, Integrate | Sum] || AnyTrue[Cases[{one, two}, (f | Derivative[__][f])[z__] :> {z}, {0, Infinity}], # =!= at &], Return[None, Module]]]];
        one = FullSimplify[one, assum]; two = FullSimplify[two, assum];
        If[Length[one] =!= Length[two], None,
          all = DeleteDuplicates[FullSimplify[Divide @@@ DeleteCases[Transpose[{one, two}], {0, 0}], assum]];
          If[Length[all] == 1 && NumericQ[First[all]] && First[all] =!= 0, First[all], None]]], 5, None]];
    If[ratio === None || ! NumericQ[ratio] || Abs[Abs[N[ratio]] - 1] < 10^-8, Return[None, Module]];
    mended = alone1[number, scaled[plain, ratio], scaled[put, ratio]];
    If[AssociationQ[mended] && (mended["tag"] === "VERIFIED" || mended["tag"] === "NUMERIC_OK" && pair =!= None), ratio, None]];
  alone[number_, plain_, put_] := Module[{got = alone1[number, plain, put], ratio},
    If[MemberQ[{"INCONCLUSIVE", "NOT_FOR_ALL", "DELTA"}, got["tag"]],
      ratio = Catch[factorOf[number, plain, put, got], _];
      If[NumericQ[ratio], got = Join[got, <|"tag" -> "COUNTEREXAMPLE", "relation" -> "ratio", "factor" -> text[ratio], "factorTeX" -> tex[ratio], "always" -> True, "namesTeX" -> {}, "withTeX" -> {}|>]]];
    KeyDrop[tryCases[number, plain, got], "pair"]];
  (* Random numbers never meet a condition such as c == 3. So a step that has one and only passed with random numbers is checked again with
     values that meet it, each of its equations in turn. *)
  equationsIn[full_] := Module[{conds = Join[Cases[full, HoldPattern[If[c_, __]] :> Hold[c], {0, Infinity}], Cases[full, HoldPattern[Boole[c_]] :> Hold[c], {0, Infinity}],
      Cases[full, HoldPattern[Which[cs__]] :> Hold[cs], {0, Infinity}], Cases[full, HoldPattern[Piecewise[rows_List, ___]] :> Hold[rows], {0, Infinity}]]},
    DeleteDuplicates[Join[Cases[conds, HoldPattern[(Equal | Unequal | SameQ | UnsameQ)[a_, b_]] :> Hold[a, b], {0, Infinity}],
      Cases[full, HoldPattern[KroneckerDelta[a_, b_]] :> Hold[a, b], {0, Infinity}], Cases[full, HoldPattern[KroneckerDelta[a_] | DiscreteDelta[a_]] :> Hold[a, 0], {0, Infinity}],
      Join @@ Cases[full, HoldPattern[KroneckerDelta[a_, b_, more__]] :> (Function[one, Hold[a, one]] /@ {b, more}), {0, Infinity}],
      Join @@ Cases[full, HoldPattern[DiscreteDelta[a_, more__]] :> (Function[one, Hold[one, 0]] /@ {a, more}), {0, Infinity}]]]];
  (* Rules that give one letter a value with which the equation holds, each with whether all else that is said of the letter is seen to hold
     then. {} where the context rules them all out, or the equation holds only at single points of an integral, which does not change it.
     None where no value was found. *)
  caseValues[eq_Hold, full_] := Module[{ends = Cases[full, HoldPattern[(Sum | Product | Table)[_, ranges__]] :> Cases[Hold[ranges], {v_, ___} :> v, {1}], {0, Infinity}], lows, highs, smooth, inner, random, letters, pairs, values, any = False, out = {}},
    lows = Join @@ Cases[full, HoldPattern[(Sum | Product | Table)[_, ranges__]] :> (Replace[#, {{v_, lo_, _, ___} :> (v -> lo), {v_, _} :> (v -> 1), _ -> Nothing}] & /@ {ranges}), {0, Infinity}];
    highs = Join @@ Cases[full, HoldPattern[(Sum | Product | Table)[_, ranges__]] :> (Replace[#, {{v_, lo_, Infinity, ___} :> (v -> lo + 1), {v_, _, hi_, ___} :> (v -> hi), {v_, hi_} :> (v -> hi), _ -> Nothing}] & /@ {ranges}), {0, Infinity}];
    smooth = Flatten@Cases[full, HoldPattern[(Integrate | NIntegrate)[_, ranges__]] :> (Replace[#, {v_, ___} :> v] & /@ {ranges}), {0, Infinity}];
    inner = lettersOf[Join[Cases[full, HoldPattern[D[_, vs__]] :> (Replace[#, {v_, ___} :> v] & /@ {vs}), {0, Infinity}], Cases[full, HoldPattern[Limit[_, v_ -> _, ___]] :> v, {0, Infinity}]]];
    random = lettersOf[Cases[avgParts, (RandomQuantity | Independent)[x__] :> {x}, {0, Infinity}]];
    letters = lettersOf[eq];
    If[IntersectingQ[letters, smooth], Return[{}, Module]];
    If[IntersectingQ[letters, Join[inner, random]], Return[None, Module]];
    pairs = If[IntersectingQ[letters, Join @@ ends], DeleteDuplicates[{eq //. lows, eq //. highs}], {eq}];
    Do[
      With[{x = First[pair], y = Last[pair]}, Module[{names, heads = lettersOf[Cases[pair, h_[___] :> h, {0, Infinity}, Heads -> True]]},
        names = SortBy[Select[Complement[lettersOf[{x, y}], heads], Head[#] === symHead &], {Count[assumParts, p_ /; ! FreeQ[p, #]] &, ToString}];
        If[names === {} && heads === {}, any = True,
          Do[
            values = Quiet@within[Solve[x == y, v], 3, {}];
            values = If[MatchQ[values, {{_Rule} ..}] && FreeQ[values, ConditionalExpression | C | _Solve | Inequality], values[[All, 1, 2]], {}];
            If[values === {} && lettersOf[{x, y}] === {v}, values = Select[Range[0, 12], TrueQ[Quiet[(x == y) /. v -> #]] &]];
            values = Take[values, UpTo[3]];
            If[values =!= {}, any = True;
              Do[With[{said = Quiet[Simplify /@ (Select[assumParts, ! FreeQ[#, v] &] /. v -> value)]},
                  If[FreeQ[said, False, {1}], AppendTo[out, {v -> value, AllTrue[said, TrueQ]}]]], {value, values}];
              Break[]],
            {v, names}]]]],
      {pair, pairs}];
    If[any, DeleteDuplicates[out], None]];
  tryCases[number_, plain_, got_] := Module[{full, equations, values, one, open = False, bad = None, whole, counted, letters, met},
    If[got["tag"] =!= "NUMERIC_OK" || circular, Return[got, Module]];
    whole = MapAt[Nest[# /. rules &, exact[#], Length[rules]] &, plain, 1];
    equations = equationsIn[whole[[1]]];
    If[equations === {}, Return[got, Module]];
    counted = lettersOf[Cases[whole[[1]], HoldPattern[(Sum | Product | Table)[_, ranges__]] :> (Replace[#, {x_, ___} :> x] & /@ {ranges}), {0, Infinity}]];
    Do[
      letters = lettersOf[eq];
      (* Where the sizes were tried one by one, a counter took every value in its range, and in examples places are made to coincide in some
         rounds. A letter that a counter is compared with is one of its values there. A number such as 50 may be past what was tried. *)
      met = (MemberQ[{"sizes", "terms"}, got["domainKind"]] && IntersectingQ[letters, counted] || got["domainKind"] === "examples") && (AllTrue[Complement[letters, counted], TrueQ[Quiet@Simplify[Element[#, Integers], assum]] &] || IntersectingQ[letters, counted] && AllTrue[List @@ eq, Head[#] === symHead &]) &&
        FreeQ[eq, _Real | _Integer?(! MemberQ[{-1, 0, 1, 2}, #] &)];
      values = Catch[caseValues[eq, whole[[1]]], _];
      If[! ListQ[values], open = open || ! met; Continue[]];
      Do[If[bad === None,
          If[AbsoluteTime[] > endAt - 2, open = True; Break[]];
          one = With[{put = MapAt[Function[h, h /. First[value]], whole, 1]}, Catch[tryCases[number, put, alone1[number, put, put]], _]];
          Which[
            ! AssociationQ[one], open = open || ! met,
            MemberQ[{"VERIFIED", "NUMERIC_OK", "BY_DEFINITION", "BY_ASSUMPTION", "SAME_TEXT"}, one["tag"]], Null,
            ! Last[value] || ! MemberQ[{"COUNTEREXAMPLE", "FALSE", "NOT_FOR_ALL", "CONDITIONAL", "HOLDS_IF", "FAILS_AT", "SAMPLE"}, one["tag"]], open = open || ! met,
            True, bad = {First[value], one, If[IntersectingQ[letters, counted], Hold @@ {First[value]} /. Hold[x_ -> y_] :> Hold[x, y], eq]}]], {value, values}];
      If[bad =!= None, Break[]], {eq, Take[equations, UpTo[8]]}];
    Which[
      bad =!= None, With[{v = bad[[1, 1]], value = bad[[1, 2]], one1 = bad[[2]]},
        Join[KeyDrop[got, {"domainKind", "points", "only", "sizes", "sizesTeX", "relation", "factor", "factorTeX"}], <|"tag" -> "CONDITIONAL", "condition" -> StringRiffle[text /@ List @@ bad[[3]], " != "],
          "conditionTeX" -> StringRiffle[tex /@ List @@ bad[[3]], " \\neq "], "conditionProved" -> False, "at" -> StringRiffle[DeleteCases[{text[v -> value], Lookup[one1, "at", ""]}, ""], ", "],
          "leftValue" -> Lookup[one1, "leftValue", ""], "rightValue" -> Lookup[one1, "rightValue", ""]|>]],
      open || Length[equations] > 8, Join[KeyDrop[got, {"domainKind", "points", "only", "sizes", "sizesTeX"}], <|"tag" -> "INCONCLUSIVE",
        "reason" -> "The two sides agree at random values, but a case in this step applies only where an equation holds, and Quod could not test it there."|>],
      True, got]];
  (* Which kind of step this is that there is no method for here, or nothing. *)
  unsupportedOf[plain_] := With[{kind = Catch[Scan[If[! FreeQ[plain, First[#]], Throw[Last[#], "kind"]] &, {
      O | SeriesData -> "a series with a remainder", MaxValue | MinValue | ArgMax | ArgMin | Maximize | Minimize -> "a greatest or least value", DSolve | DSolveValue -> "the solutions of a differential equation",
      Conditioned -> "a conditional average or probability", avgHeads | avgOf | Distributed -> "an average", Limit -> "a limit", Grad | Div | Curl | Laplacian -> "a derivative by a vector or a matrix",
      Norm | Dot | Tr | Det | Inverse | MatrixExp | MatrixPower | KroneckerProduct | PauliMatrix -> "matrices or vectors"}]; None, "kind"]},
    If[kind === None, "", "This step has " <> kind <> " in it of a form that Quod does not support with Wolfram. Nothing was shown either way."]];
  alone1[number_, plain_, put_] := Module[{got, early, seen = Null, stop, from = AbsoluteTime[]},
    leftOut = quodLeftOut[Nest[# /. rules &, plain, Length[rules]]];
    If[leftOut =!= {}, Return[With[{said = shownText[First[leftOut]]}, Join[unmade["ERROR", plain, from], <|"ignoredTeX" -> tex[HoldForm @@ First[leftOut]],
      "error" -> "The condition " <> said <> " is no part of a range, so it would be ignored and every term taken. Write it inside instead, as If[" <> said <> ", term, 0] in a sum or an integral and If[" <> said <> ", term, 1] in a product."|>]], Module]];
    (* Pairs i < j, tensor factors and tables up to a letter are soon worked out for small sizes, where a proof is slow and seldom found. *)
    early = If[bySize[plain], sized[plain], Null];
    If[AssociationQ[early] && KeyExistsQ[early, "differs"], Return[Join[unmade["INCONCLUSIVE", plain, from], differing[early]], Module]];
    If[! AssociationQ[early] && byWorld[plain], stopAt = Min[endAt, AbsoluteTime[] + 13]; seen = worldOf[plain]; stopAt = endAt;
      If[AssociationQ[seen], Return[Join[unmade["INCONCLUSIVE", plain, from], asWorld[seen]], Module]]];
    stopAt = endAt - (Length[steps] - number) Min[6, timeShare/(2 Length[steps])];
    If[AssociationQ[early], stopAt = Min[stopAt, AbsoluteTime[] + 10]];
    (* An endless sum of unnamed terms may be proved by the general rules, but not by waiting. *)
    If[seen === Null && ! FreeQ[plain, HoldPattern[Sum[_, ___, {_, _, Infinity}, ___]]], stop = stopAt; seen = worldOf[plain]; stopAt = stop;
      If[AssociationQ[seen], If[KeyExistsQ[seen, "differs"], stopAt = endAt; Return[Join[unmade["INCONCLUSIVE", plain, from], asWorld[seen]], Module]]; stopAt = Min[stopAt, AbsoluteTime[] + 4]]];
    got = Catch[TimeConstrained[BlockRandom[SeedRandom[1]; byLaws[plain, put]], Max[0.2, stopAt + 1 - AbsoluteTime[]], "late"], _];
    stopAt = endAt;
    If[MemberQ[{"INCONCLUSIVE", "TIMEOUT"}, If[AssociationQ[got], got["tag"], "TIMEOUT"]],
      If[early === Null, early = sized[plain]];
      If[AssociationQ[early], Return[Join[If[AssociationQ[got], got, unmade["TIMEOUT", plain, from]], If[KeyExistsQ[early, "differs"], differing[early],
        <|"tag" -> "NUMERIC_OK", "points" -> early["agrees"], "only" -> early["only"], "domainKind" -> "sizes",
          "sizesTeX" -> (StringRiffle[Function[one, tex[HoldForm[a == b] /. {a -> First[one], b -> Last[one]}]] /@ #, ", "] & /@ early["sizes"])|>]], Module]]];
    (* Where several places share a greatest value, Wolfram names one of them and the paper may name another. *)
    If[! AssociationQ[seen] && ! FreeQ[plain, ArgMax | ArgMin] && AssociationQ[got] && MemberQ[{"COUNTEREXAMPLE", "FALSE", "FAILS_AT", "CONDITIONAL", "NOT_FOR_ALL"}, got["tag"]],
      Return[Join[unmade["ERROR", plain, from], <|"reason" -> "Quod could not tell whether the greatest or least value is taken at one place only, and Wolfram may name another place than the paper."|>], Module]];
    If[MemberQ[{"INCONCLUSIVE", "TIMEOUT", "NOTHING_RANDOM"}, If[AssociationQ[got], got["tag"], "TIMEOUT"]], With[{few = outcomesOf[plain]},
      If[AssociationQ[few], Return[Join[If[AssociationQ[got], got, unmade["TIMEOUT", plain, from]], asOutcomes[few]], Module]]]];
    If[MemberQ[{"INCONCLUSIVE", "TIMEOUT", "UNSOLVED"}, If[AssociationQ[got], got["tag"], "TIMEOUT"]], If[seen === Null, seen = worldOf[plain]];
      If[AssociationQ[seen], Return[Join[If[AssociationQ[got], got, unmade["TIMEOUT", plain, from]], asWorld[seen]], Module]]];
    If[AssociationQ[got] && KeyExistsQ[got, "tag"], If[got["tag"] === "INCONCLUSIVE" && Lookup[got, "at", ""] === "", Join[got, <|"reason" -> unsupportedOf[plain]|>], got],
      unmade[If[got === "late", "TIMEOUT", "INCONCLUSIVE"], plain, from]]];
  (* Wolfram gives 1/(1 - x) for the sum of x^n whatever x is. So each endless sum of a step is asked for its convergence: "all" where it
     has no value whatever the conditions allow, a condition where it has one only under that, "open" where values were seen for which
     its terms do not become small. *)
  endless1[HoldComplete[h_, body_, ranges_List], around_List] := Module[{lists = Hold[ranges][[1]], ends, term, vars, facts, raw, held, free, grows, tried = 0, at, draw},
    ends = Select[lists, ! FreeQ[#, DirectedInfinity] &];
    If[ends === {} || ! AllTrue[ends, Length[#] == 3 || Length[#] == 4 && NumericQ[Last[#]] &], Return[None, Module]];
    vars = First /@ ends;
    term = Quiet@within[body, 2, $Failed];
    If[! FreeQ[term, $Failed | avgOf | Alternatives @@ matrixHeadsAll] || ! FreeQ[term, e_ /; unknownQ[e]] ||
      ! FreeQ[term, Alternatives @@ Flatten@Cases[matAssumParts, HoldPattern[Element[m_, _Matrices | _Vectors]] :> If[MemberQ[{Alternatives, List}, Head[m]], List @@ m, m], {0, Infinity}]], Return[None, Module]];
    facts = Join[Select[scalarAssumParts, IntersectingQ[varsOf[#], varsOf[term]] && FreeQ[#, e_ /; unknownQ[e]] &], Join @@ (If[MemberQ[vars, First[#]] || FreeQ[term, First[#]], {}, Last[#]] & /@ around)];
    held = If[facts === {}, True, And @@ facts];
    If[h === Sum,
      (* Wolfram tells it of 1/(n Log[n]), but not of -1/(n Log[n]) or x/(n Log[n]). *)
      raw = Quiet@within[And @@ (Function[flip, SumConvergence[If[Head[term] === Times, DeleteCases[term, c_ /; FreeQ[c, Alternatives @@ vars]], term] /. flip, If[Length[vars] == 1, First[vars], vars], Assumptions -> held]] /@
        (Thread[vars -> #] & /@ Tuples[Function[one, Join[If[one[[3]] === Infinity, {First[one]}, {}], If[one[[2]] === -Infinity, {-First[one]}, {}]]] /@ ends])), 4, $Failed];
      If[raw === False, Return["all", Module]];
      If[FreeQ[raw, $Failed | SumConvergence] && raw =!= True,
        raw = Quiet@within[FullSimplify[raw, held], 3, raw] //. {HoldPattern[Power[E, u_] > 1] :> u > 0, HoldPattern[Power[E, u_] < 1] :> u < 0};
        If[raw === False || TrueQ[Quiet@within[FullSimplify[! raw, held], 2, False]], Return["all", Module]];
        If[raw =!= True, Return[If[FreeQ[raw, Alternatives @@ (First /@ around)], raw, "open"], Module]]]];
    (* Where Wolfram cannot tell, and to be sure where it says yes, the terms are looked at far out. *)
    free = Complement[varsOf[term], vars];
    draw[v_] := If[TrueQ[Quiet@within[Simplify[Element[v, Integers], held], 0.5, False]], RandomInteger[{1, 5}], RandomChoice[{3, 1}/4 -> {1, -1}] RandomChoice[{1, 2}] RandomInteger[{2, 29}]/10];
    grows = {};
    Quiet@within[While[tried++ < 150 && Length[grows] < 6,
      at = (# -> draw[#]) & /@ free;
      If[TrueQ[held /. at], AppendTo[grows, TrueQ[quodGrows @@ Join[Hold[Evaluate[term /. at]], Hold @@ (lists /. at), Hold[h]]]]];
      If[free === {} && grows =!= {}, Break[]]], 4, Null];
    Which[grows === {} || ! Or @@ grows, None, And @@ grows, "all", True, "open"]];
  endless[held_Hold] := Module[{sums, around, found, conditions},
    sums = DeleteDuplicates@Cases[held, HoldPattern[(h : Sum | Product)[b_, r__List]] /; ! FreeQ[Hold[r], HoldPattern[Infinity] | _DirectedInfinity] :> HoldComplete[h, b, {r}], {0, Infinity}];
    If[sums === {}, Return[None, Module]];
    around = Join[
      Join @@ Cases[held, HoldPattern[(Sum | Product | Table)[_, r__List]] :> Cases[Hold[r], {v_, lo_, hi_, ___} :> {v, {Element[v, Integers], v >= lo, v <= hi}}], {0, Infinity}],
      Join @@ Cases[held, HoldPattern[Integrate[_, r__List]] :> Cases[Hold[r], {v_, lo_, hi_} :> {v, {Element[v, Reals], lo < v < hi}}], {0, Infinity}]];
    found = Quiet[endless1[#, List @@ around] & /@ sums];
    conditions = DeleteDuplicates[DeleteCases[found, None | "all" | "open"]];
    Which[MemberQ[found, "all"], "all", MemberQ[found, "open"], "open", conditions === {}, None, True, And @@ conditions]];
  settled[got_, number_, plain_] := Module[{held, said, passed, again, clean},
    If[! AssociationQ[got] || circular || FreeQ[{plain, rules}, HoldPattern[Infinity] | _DirectedInfinity] ||
      ! MemberQ[{"VERIFIED", "NUMERIC_OK", "UNSURE_ASSUMPTIONS", "HOLDS_IF", "FAILS_AT", "CONDITIONAL", "COUNTEREXAMPLE", "FALSE", "NOT_FOR_ALL", "INCONCLUSIVE"}, got["tag"]], Return[got, Module]];
    held = substitute[exact[If[Length[plain] > 2, Join[plain[[1]], plain[[3]]], plain[[1]]]]];
    (* That a sum is infinite can be what the step says. *)
    If[! FreeQ[held //. {HoldPattern[(Sum | Product | Integrate)[b_, __]] :> b, HoldPattern[Limit[b_, __]] :> b}, HoldPattern[Infinity] | HoldPattern[ComplexInfinity] | _DirectedInfinity], Return[got, Module]];
    said = TimeConstrained[Block[{stopAt = AbsoluteTime[] + 8}, BlockRandom[SeedRandom[2]; endless[held]]], 9, None];
    If[said === None, Return[got, Module]];
    clean = Join[KeyDrop[got, {"points", "only", "domainKind", "sizes", "sizesTeX", "at", "leftValue", "rightValue", "relation", "factor", "factorTeX", "offsetTeX", "condition", "conditionTeX", "conditionProved", "reason"}],
      <|"evidence" -> {}, "statement" -> "", "decided" -> "", "asWritten" -> False, "evaluated" -> "", "evaluatedResult" -> ""|>];
    passed = MemberQ[{"VERIFIED", "NUMERIC_OK", "UNSURE_ASSUMPTIONS", "HOLDS_IF", "FAILS_AT"}, got["tag"]];
    Which[
      said === "all", Join[clean, <|"tag" -> "UNDEFINED"|>],
      got["tag"] === "INCONCLUSIVE", got,
      said === "open", If[passed || MemberQ[{"COUNTEREXAMPLE", "FALSE", "CONDITIONAL", "NOT_FOR_ALL"}, got["tag"]],
        Join[clean, <|"tag" -> "INCONCLUSIVE", "reason" -> "An infinite sum in this step does not converge for every value that the context allows, and Quod could not tell for which values it does."|>], got],
      MemberQ[{"VERIFIED", "NUMERIC_OK"}, got["tag"]],
        Join[clean, <|"tag" -> "HOLDS_IF", "condition" -> text[said], "conditionTeX" -> tex[said], "conditionProved" -> (got["tag"] === "VERIFIED")|>],
      passed, With[{both = {Lookup[got, "conditionTeX", ""], tex[said]}}, Join[clean, <|"tag" -> "HOLDS_IF", "condition" -> StringRiffle[{Lookup[got, "condition", ""], text[said]}, " && "],
        "conditionTeX" -> StringRiffle[DeleteDuplicates[DeleteCases[both, ""]], " \\text{ and } "], "conditionProved" -> Lookup[got, "conditionProved", True]|>]],
      (* It may have failed only where the sum has no value. *)
      True, again = With[{c = named[said]}, Quiet@TimeConstrained[quodCheck[defsIn, Join[givenIn, Hold[c]], {stepsIn[[number]]}, Max[2, Min[8, endAt - AbsoluteTime[]]], False], 10, None]];
        Which[! MatchQ[again, {_Association}], got,
          MemberQ[{"VERIFIED", "NUMERIC_OK"}, again[[1]]["tag"]], Join[clean, <|"tag" -> "HOLDS_IF", "condition" -> text[said], "conditionTeX" -> tex[said], "conditionProved" -> (again[[1]]["tag"] === "VERIFIED")|>],
          MemberQ[{"COUNTEREXAMPLE", "FALSE"}, again[[1]]["tag"]], again[[1]],
          True, Join[clean, <|"tag" -> "INCONCLUSIVE", "reason" -> "An infinite sum in this step does not converge for every value that the context allows."|>]]]];
  results = MapThread[settled[alone[##], #1, #2] &, {Range[Length[steps]], arranged[plainSteps], arranged[steps]}];
  results = MapAt[Join[#, <|
      "defsTeX" -> Table[ToString[shownDef[Extract[defsIn, i, HoldComplete] /. Verbatim[Pattern][x_, Verbatim[Blank][]] :> x]], {i, Length[defsIn]}],
      "assumTeX" -> Table[ToString[TeXForm[Extract[givenIn, i, HoldForm]]], {i, Length[givenIn]}]|>] &, results, 1];
  If[! fields, Return[results, Module]];
  FromCharacterCode[ToCharacterCode[ExportString[results, "RawJSON", "Compact" -> True]], "UTF-8"]
];

(* Whether the terms of an endless sum, with numbers for all else, are seen not to become small far out, or the factors of an endless product
   to stay above 1. Then it has no value, whatever a sum of its first terms is continued to. *)
quodGrows[body_, ranges__List, kind_ : Sum] := Module[{end = SelectFirst[{ranges}, ! FreeQ[#, DirectedInfinity] &, None], others, size, far},
  If[end === None, Return[False, Module]];
  others = Replace[#, {{v_, lo_, ___} :> (v -> If[FreeQ[lo, DirectedInfinity], lo + 1, 1])}] & /@ DeleteCases[{ranges}, end];
  size[k_] := With[{x = Quiet@N[body /. First[end] -> k /. others, 20]}, Which[! NumberQ[x] || x === Overflow[], $Failed, kind === Product, If[Abs[x] >= 1, Abs[x - 1], 0], True, Abs[x]]];
  far[n_] := Max @@ Table[size[If[Last[Take[end, UpTo[3]]] === Infinity, If[FreeQ[end[[2]], DirectedInfinity], end[[2]], 0] + If[Length[end] > 3, end[[4]], 1] (n + i), -n - i]], {i, 0, 3}];
  If[kind === Sum && Quiet@TimeConstrained[quodSlow[body /. others, end], 1.5, False], Return[True, Module]];
  With[{seen = Quiet@TimeConstrained[far /@ {1000, 2000, 4000}, 1.5, $Failed]},
    If[MatchQ[seen, {__?NumberQ}], TrueQ[seen[[3]] >= 19/20 seen[[2]] && seen[[2]] >= 19/20 seen[[1]] && seen[[3]] > 10^-8],
      (* Such as x^(2^n), which is too large to be written out that far. *)
      With[{near = Quiet@TimeConstrained[far /@ {2, 6, 10}, 1.5, $Failed]}, MatchQ[near, {__?NumberQ}] && TrueQ[near[[3]] >= 100 near[[2]] && near[[2]] >= 100 near[[1]] && near[[3]] > 10^8]]]]];

(* Whether the terms of an endless sum fall as slowly as those of 1/(n Log[n]), which has no value either. Terms f[n] that fall have a sum only
   if 2^k f[2^k] has one, by Cauchy, and there these are 1/(k Log[2]). The way out is gone in steps, and given up where the terms fall much faster. *)
quodSlow[body_, {n_, lo_, hi_, step_ : 1}] := Module[{from, f, near, sign, sizes, found},
  from = If[hi === Infinity, If[FreeQ[lo, DirectedInfinity], lo, 0], If[FreeQ[hi, DirectedInfinity], hi, 0]];
  f[k_] := N[body /. n -> from + If[hi === Infinity, 1, -1] step N[k, 30], 20];
  near = f /@ Flatten[Table[m + i, {m, {1000, 2000, 4000}}, {i, 0, 3}]];
  If[! MatchQ[near, {__?NumberQ}] || ! FreeQ[near, Complex], Return[False, Module]];
  sign = Sign[First[near]];
  sizes = sign near[[{1, 5, 9}]];
  If[! AllTrue[sign near, Positive] || ! TrueQ[GreaterEqual @@ (sign near)] || ! AllTrue[Ratios[sizes], 2/5 <= # < 1/2 &], Return[False, Module]];
  found = {4000 sizes[[3]]};
  Do[With[{x = sign 2^k f[2^k]},
    If[! NumberQ[x] || Head[x] === Complex || ! TrueQ[0 < x <= Last[found]] || k > 64 && x < 2/5 Last[found], Return[False, Module]];
    AppendTo[found, x]], {k, 2^Range[6, 17]}];
  With[{r = Ratios[Take[found, -3]]}, AllTrue[r, # >= 4999/10000 &] && Abs[r[[2]] - r[[1]]] < 1/100]];

(* Whether Wolfram would answer before the question is complete. Inside a sum up to n it asks EvenQ[i] while i is still a name, and
   gets False. And it takes x[i] and x[j] for unrelated in a derivative by x[j], though i may be j. (A derivative of a whole sum is done right.) *)
tooEarly[e_, facts_List] := Module[{asks = {EvenQ, OddQ, PrimeQ, PrimePowerQ, IntegerQ, NumberQ, NumericQ, SameQ, UnsameQ, CoprimeQ, MemberQ, FreeQ, MatchQ, TrueQ, SquareFreeQ}, apart},
  apart[one_, two_] := AnyTrue[Transpose[{List @@ one, List @@ two}], Function[pair, With[{p = pair[[1]], q = pair[[2]]},
    NumberQ[p] && NumberQ[q] && p != q || ! FreeQ[facts, HoldPattern[Unequal[p, q]] | HoldPattern[Unequal[q, p]]]]]];
  ! FreeQ[e, HoldPattern[(Sum | Product)[b_, r__]] /; AnyTrue[Cases[Hold[r], {v_, ends__} /; ! AllTrue[{ends}, NumberQ] :> v],
      Function[v, ! FreeQ[Hold[b], h_[x__] /; MemberQ[asks, Unevaluated[h]] && ! FreeQ[Hold[x], v]]]]] ||
  ! FreeQ[e, HoldPattern[D[b_, v__]] /; AnyTrue[Replace[{v}, {t_, _} :> t, {1}], Function[t, ! AtomQ[t] && Head[t] =!= List &&
      With[{h = Head[t], k = Length[t]}, AnyTrue[Cases[Hold[b] /. HoldPattern[(Sum | Product)[__]] -> 0, c : h[__] /; Length[Unevaluated[c]] == k :> c, {0, Infinity}],
        # =!= t && ! apart[#, t] &]]]]]];

(* Sums, products and integrals of terms and functions known only by name. Both sides are brought to one form by rules that hold for
   all of them: a finite sum is taken apart term by term and written with P[body] at its two ends, its index moved so that a term is
   plain a[i]; an integral likewise, with parts integrated so that derivatives leave the first function. An integral is taken apart
   only over a finite range and where all that is known in it is continuous. Else, as for infinite ranges, it is used only whole, since
   its parts may not exist: Integrate[f[x + 1] - f[x]] over all x need not be 0. So "proved" holds wherever what is written exists.
   Where that shows nothing, sums are written out for a few whole numbers with random numbers for the terms.
   Gives <|"proved" -> True|>, <|"differs" -> {at, left, right}|>, <|"agrees" -> points, "sizes" -> text|> or None. *)
quodRules[sides_Hold, facts_List, opaque_] := Module[
  {symHead, dummy, raw, intIn, sumIn, proIn, inert, p, w, ix, posexp, pexp, lg, own, callQ, stop, rename, bound = {}, free, known, positive, real, about,
   nf, one, terms, factors, term, make, shifted, moved, tame, infinite, longEnough, whole, posQ, logOf, tidy, byParts, closed, wrap, gap, groups, assume, isZero, highest, usual, simplest, ended, ends, written, said,
   body, end, f, g, order, piece, i, j, size, signs, t},
  symHead = Head[Unevaluated[dummy]];
  own = {intIn, sumIn, proIn, p, w, ix, posexp, pexp, lg};
  stop[] := Throw[None, "quodRules"];
  callQ[e_] := ! AtomQ[e] && With[{h = Head[e]}, Which[
    MatchQ[h, Derivative[__][_]], Head[First[h]] === symHead && ! NameQ["System`" <> ToString[First[h]]],
    True, Head[h] === symHead && ! NameQ["System`" <> ToString[h]] && ! MemberQ[own, h]]];
  terms[e_] := If[Head[e] === Plus, List @@ e, {e}];
  factors[e_] := If[Head[e] === Times, List @@ e, {e}];
  inert[h_] := MemberQ[{intIn, sumIn, proIn}, h];
  infinite[e_] := ! FreeQ[e, DirectedInfinity | Indeterminate];
  Catch[
    If[! FreeQ[sides, Limit | Series | NIntegrate | NSum | NProduct | Boole | Grad | Div | Curl | Laplacian | Dot], stop[]];
    (* These would be worked out while a sum is only a name, or its variable no number yet. *)
    If[! FreeQ[sides, HoldPattern[D[b_, v__]] /; ! FreeQ[Hold[b], Integrate | Sum | Product] || ! MatchQ[Hold[v], Hold[(_?AtomQ | {_?AtomQ, _}) ..]]] ||
        ! FreeQ[sides, EvenQ | OddQ | PrimeQ | IntegerQ | NumberQ | NumericQ | SameQ | UnsameQ | MatchQ | FreeQ | MemberQ | TrueQ | CoprimeQ | Table | Array | Length | Total | Module | With | Block], stop[]];
    raw = List @@ (sides /. {Integrate -> intIn, Sum -> sumIn, Product -> proIn});
    If[Length[raw] != 2 || ! AllTrue[raw, FreeQ[#, _List?(Function[l, Length[l] < 2 || Length[l] > 3 || Head[First[l]] =!= symHead])] &] || ! FreeQ[raw, Derivative[__][_?inert]], stop[]];
    (* Every variable of a sum or an integral gets a name of its own. *)
    rename[e_?AtomQ] := e;
    rename[h_[b_, first_, more__]] /; inert[h] := rename[h[h[b, more], first]];
    rename[h_[b_, r_]] /; inert[h] := Module[{new, inner = rename[b], range},
      range = Replace[r, {{v_, hi_} /; h =!= intIn :> {v, 1, hi}, {_, _, _} -> r, _ :> stop[]}];
      If[Head[First[range]] =!= symHead, stop[]];
      AppendTo[bound, new];
      h[inner /. First[range] -> new, {new, rename[range[[2]]], rename[range[[3]]]}]];
    rename[e_] := rename /@ e;
    raw = rename /@ raw;
    If[FreeQ[raw, _[b_, {_, _, _}] /; ! FreeQ[b, _?callQ]], stop[]];
    free = Complement[DeleteDuplicates@Cases[raw, s_ /; Head[s] === symHead && ! NumericQ[s], {0, Infinity}], bound];
    known = Flatten[Flatten[If[Head[#] === And, List @@ #, {#}] & /@ facts] /. HoldPattern[Element[all_Alternatives, d_]] :> (Element[#, d] & /@ List @@ all)];
    said = known;
    known = Select[known, FreeQ[#, _Sum | _Product | _Integrate] &];
    (* What is said of p[i], where i stands for no value in the step, is said for every i. *)
    about[fact_] := Module[{inner = fact, over = None, call},
      If[MatchQ[fact, HoldPattern[ForAll[_, _]]], over = Flatten[{fact[[1]]}]; inner = fact[[2]]];
      call = DeleteDuplicates@Cases[inner, _?callQ, {0, Infinity}];
      If[Length[call] =!= 1, Return[None, Module]];
      With[{call = First[call]}, If[! AllTrue[List @@ call, Head[#] === symHead && If[over === None, ! MemberQ[free, #], MemberQ[over, #]] &] || ! DuplicateFreeQ[List @@ call], Return[None, Module]];
      Switch[inner,
        HoldPattern[Greater[call, _?NonNegative]] | HoldPattern[Less[_?NonNegative, call]] | HoldPattern[Inequality[_?NonNegative, Less, call, __]] | HoldPattern[Less[_?NonNegative, call, _]] |
          HoldPattern[Element[call, PositiveReals | PositiveIntegers]], {Head[call], Length[call], "positive", MatchQ[inner, HoldPattern[Greater[call, 0]] | HoldPattern[Less[0, call]] | HoldPattern[Element[call, PositiveReals]]]},
        HoldPattern[Element[call, Reals]], {Head[call], Length[call], "real", True},
        _, None]]];
    positive = Cases[about /@ known, {h_, k_, "positive", _} :> {h, k}];
    real = Cases[about /@ known, {h_, k_, _, _} :> {h, k}];
    (* Limits of sums are whole numbers. One of which nothing more is said is taken to be at least 1. *)
    usual = Complement[Cases[Cases[raw, h_[_, {_, lo_, hi_}] /; h =!= intIn :> {lo, hi}, {0, Infinity}], s_ /; Head[s] === symHead && ! NumericQ[s], {0, Infinity}], bound];
    assume = And @@ Join[Select[known, about[#] === None &], Element[#, Integers] & /@ usual,
      # >= 1 & /@ Select[usual, Function[s, FreeQ[DeleteCases[known, HoldPattern[Element[_, Integers | Reals]]], s]]]];
    longEnough[lo_, hi_] := longEnough[lo, hi] = TrueQ[Quiet@TimeConstrained[Simplify[hi - lo + 1 >= 0, assume], 1, False]];
    posQ[x_] := posQ[x] = Module[{stand, calls = Select[DeleteDuplicates@Cases[{x}, _?callQ, {0, Infinity}], MemberQ[positive, {Head[#], Length[#]}] &]},
      stand = Table[Module[{s}, s], {Length[calls]}];
      TrueQ[Quiet@TimeConstrained[Simplify[(x /. Thread[calls -> stand]) > 0, assume && And @@ (# > 0 & /@ stand)], 1, False]]];
    tidy[e_] := e /. c_?callQ :> With[{t = Head[c] @@ (Expand /@ List @@ c)}, t /; True];
    (* Continuous wherever its unnamed functions are. *)
    tame[e_, v_] := FreeQ[e, v] || e === v || MatchQ[e, _Plus | _Times] && AllTrue[List @@ e, tame[#, v] &] ||
      MatchQ[e, Power[_, _Integer?Positive]] && tame[First[e], v] || MatchQ[e, Power[_, _]] && (First[e] === E || TrueQ[Positive[First[e]]]) && tame[Last[e], v] ||
      MatchQ[e, _Sin | _Cos | _Sinh | _Cosh] && tame[First[e], v] || callQ[e] && AllTrue[List @@ e, tame[#, v] &] || Head[e] === p && tame[e[[2]], v];
    nf[e_?AtomQ] := e;
    nf[e_] := Which[
      inert[Head[e]], one[Head[e], nf[e[[1]]], e[[2, 1]], Expand[nf[e[[2, 2]]]], Expand[nf[e[[2, 3]]]]],
      MatchQ[e, _Plus | _Times | Power[_, _Integer?Positive]], wrap[Expand[nf /@ e]],
      Head[e] === Log && Length[e] == 1, logOf[nf[First[e]]],
      True, wrap[nf /@ e]];
    wrap[e_] := e //. {posexp[a_] posexp[b_] :> posexp[Expand[a + b]], Power[posexp[a_], k_?NumericQ] /; Im[k] == 0 :> posexp[Expand[k a]],
      pexp[a_] pexp[b_] :> pexp[Expand[a + b]], Power[pexp[a_], k_Integer] :> pexp[Expand[k a]], posexp[a_] pexp[b_] :> pexp[Expand[(a /. Log -> lg) + b]]};
    (* The logarithm of a product of positive numbers is a sum. *)
    logOf[x_] := Module[{fs = factors[x], each},
      each = Function[f, Which[Head[f] === posexp, First[f],
        MatchQ[f, Power[E, _]] && TrueQ[Quiet@Simplify[Element[Last[f], Reals], assume]], Last[f],
        MatchQ[f, Power[_, _]] && posQ[First[f]] && TrueQ[Quiet@Simplify[Element[Last[f], Reals], assume]], Last[f] Log[First[f]],
        posQ[f], Log[f], True, None]] /@ fs;
      If[MemberQ[each, None], Log[x], Expand[Total[each]]]];
    one[proIn, b_, v_, lo_, hi_] := Module[{fs = factors[b], logs},
      If[infinite[{lo, hi}] || ! longEnough[lo, hi], stop[]];
      logs = logOf[b];
      If[logs =!= Log[b] || posQ[b], posexp[one[sumIn, logs, v, lo, hi]],
        pexp[one[sumIn, Total[Function[f, Which[Head[f] === posexp, First[f] /. Log -> lg, Head[f] === pexp, First[f], MatchQ[f, Power[E, _]], Last[f],
          MatchQ[f, Power[_, _Integer]], Last[f] lg[First[f]], True, lg[f]]] /@ fs], v, lo, hi]]]];
    one[h_, b_, v_, lo_, hi_] := If[infinite[{lo, hi}] || If[h === sumIn, ! longEnough[lo, hi], ! tame[b, v]], whole[h, b, v, lo, hi],
      Expand[Total[term[h, #, v, lo, hi] & /@ terms[Expand[b]]]]];
    term[h_, t_, v_, lo_, hi_] := Module[{out, in, found},
      out = Times @@ Select[factors[t], FreeQ[#, v] &]; in = Times @@ Select[factors[t], ! FreeQ[#, v] &];
      If[in === 1, Return[out (hi - lo + If[h === sumIn, 1, 0]), Module]];
      If[! FreeQ[Cases[in, p[_, _, ends_] :> ends, {0, Infinity}], v] || ! FreeQ[in, w], stop[]];
      If[FreeQ[in, _?callQ] && FreeQ[in, p],
        found = Quiet@TimeConstrained[If[h === sumIn, Sum[in, {v, lo, hi}], Integrate[in, {v, lo, hi}, Assumptions -> assume]], 1, $Failed];
        Return[If[FreeQ[found, $Failed | Sum | Integrate | ConditionalExpression], Expand[out found], out make[h, in, v, lo, hi]], Module]];
      found = shifted[h, in, v, lo, hi];
      Expand[out Function[{body, u, a, z}, Total[Function[x, With[{c = Times @@ Select[factors[x], FreeQ[#, u] &]}, c make[h, x/c, u, a, z]]] /@ terms[Expand[body]]]] @@ found]];
    (* Forms of a sum or an integral in which an unnamed term has the variable itself as its argument. The simplest is taken. *)
    moved[h_, in_, v_, lo_, hi_] := Module[{args, forms = {}, u, rate, rest, body},
      args = DeleteDuplicates@Select[Flatten[List @@@ Cases[{in}, _?callQ, {0, Infinity}]], ! FreeQ[#, v] && FreeQ[#, _?callQ] && FreeQ[#, p] &];
      Do[
        rate = Expand[D[g, v]]; rest = Expand[g - rate v];
        If[FreeQ[{rate, rest}, v],
          If[h === sumIn && ! MemberQ[{1, -1}, rate], Continue[]];
          If[infinite[{lo, hi}] && ! TrueQ[Quiet@Simplify[rate > 0, assume]] && ! TrueQ[Quiet@Simplify[rate < 0, assume]], Continue[]];
          body = tidy[in /. v -> (u - rest)/rate]/If[h === sumIn, 1, rate];
          AppendTo[forms, Which[h === sumIn && rate === -1, {body, u, Expand[rest - hi], Expand[rest - lo]},
            infinite[{lo, hi}] && ! TrueQ[Quiet@Simplify[rate > 0, assume]], {-body, u, ended[hi, rate, rest], ended[lo, rate, rest]},
            True, {body, u, ended[lo, rate, rest], ended[hi, rate, rest]}]],
          If[h === intIn && ! infinite[{lo, hi}] && tame[g, v],
            body = Quiet@TimeConstrained[Simplify[(in /. g -> u)/(rate /. g -> u)], 1, $Failed];
            If[FreeQ[body, $Failed | v], AppendTo[forms, {body, u, Expand[g /. v -> lo], Expand[g /. v -> hi]}]]]],
        {g, args}];
      forms];
    ended[at_, rate_, rest_] := If[infinite[at], If[TrueQ[Quiet@Simplify[rate > 0, assume]], at, -at], Expand[rate at + rest]];
    simplest = Function[forms, With[{plain = Replace[#, {b_, u_, a_, z_} :> {{b /. u -> ix[1], a, z}, {b, u, a, z}}] & /@ forms},
      Last[First[SortBy[plain, {LeafCount[First[#]] &, First}]]]]];
    shifted[h_, in_, v_, lo_, hi_] := Module[{forms = moved[h, in, v, lo, hi]},
      If[forms === {}, {in, v, lo, hi}, simplest[{Expand[#1], #2, #3, #4} & @@@ forms]]];
    (* p[kinds, body in ix[1], ix[2], ..., ends] stands for the sum or integral up to these ends. *)
    make[h_, in_, v_, lo_, hi_] := Module[{inner, rest, all, pieces, bodies = {}, kinds, vars, ends, at, parts},
      pieces = Select[factors[in], ! FreeQ[#, p] &]; rest = Times @@ Select[factors[in], FreeQ[#, p] &];
      If[h === intIn && pieces === {}, parts = byParts[rest, v]; If[parts =!= None,
        Return[Expand[(parts[[1]] /. v -> hi) - (parts[[1]] /. v -> lo) + Total[term[h, #, v, lo, hi] & /@ terms[Expand[parts[[2]]]]]], Module]]];
      kinds = {h}; vars = {v}; ends = {};
      Do[
        inner = Replace[piece, {q_p :> {q, 1}, Power[q_p, k_Integer?Positive] :> {q, k}, _ :> stop[]}];
        Do[With[{new = Table[Module[{s}, s], {Length[inner[[1, 1]]]}]},
            kinds = Join[kinds, inner[[1, 1]]]; vars = Join[vars, new]; ends = Join[ends, inner[[1, 3]]];
            AppendTo[bodies, inner[[1, 2]] /. Table[ix[j] -> new[[j]], {j, Length[new]}]]], {inner[[2]]}],
        {piece, pieces}];
      If[Length[vars] > 4, stop[]];
      all = rest Times @@ bodies;
      at[end_] := First[Sort[Table[p[kinds[[order]], all /. Table[vars[[order[[j]]]] -> ix[j], {j, Length[vars]}], Prepend[ends, end][[order]]], {order, Permutations[Range[Length[vars]]]}]]];
      at[hi] - at[If[h === sumIn, Expand[lo - 1], lo]]];
    (* {f, g} with the integrand equal to f' + g, where g has lower derivatives of the first function that can lose one. Else None. *)
    byParts[body_, v_] := Module[{fs = factors[body], orders, heads, top, below, power, rest, base},
      orders = Cases[fs, (q : (f_[v] | Power[f_[v], _Integer?Positive])) /; callQ[If[Head[q] === Power, First[q], q]] :>
        With[{head = If[Head[q] === Power, Head[First[q]], Head[q]], k = If[Head[q] === Power, Last[q], 1]},
          If[MatchQ[head, Derivative[_][_]], {First[head], head[[0, 1]], k, q}, {head, 0, k, q}]]];
      heads = Sort[DeleteDuplicates[orders[[All, 1]]]];
      Do[
        top = Last[SortBy[Select[orders, First[#] === f &], #[[2]] &]];
        If[top[[2]] >= 1 && top[[3]] == 1,
          base = If[top[[2]] == 1, f, Derivative[top[[2]] - 1][f]][v];
          below = SelectFirst[orders, First[#] === f && #[[2]] == top[[2]] - 1 &, None];
          power = If[below === None, 0, below[[3]]];
          rest = body/top[[4]]/If[below === None, 1, below[[4]]];
          If[FreeQ[rest, top[[4]]], Return[{base^(power + 1)/(power + 1) rest, -base^(power + 1)/(power + 1) D[rest, v]}, Module]]],
        {f, Take[heads, UpTo[1]]}];
      None];
    whole[h_, b_, v_, lo_, hi_] := Module[{forms = moved[h, b, v, lo, hi], depth, best},
      If[! FreeQ[b, p | w | posexp | pexp], stop[]];
      best = If[forms === {}, {b, v, lo, hi}, simplest[{Expand[#1], #2, #3, #4} & @@@ forms]];
      w[h, best[[1]] /. best[[2]] -> ix[1], best[[3]], best[[4]]]];
    isZero[e_] := e === 0 || Module[{tokens = DeleteDuplicates@Cases[{e}, _p | _w, {0, Infinity}], stand},
      stand = Table[Module[{s}, s], {Length[tokens]}];
      TrueQ[Quiet@TimeConstrained[Simplify[(e /. Thread[tokens -> stand]) == 0, assume], 3, False]]];
    closed[e_] := e /. {(h : posexp | pexp)[s_] :> Times @@ (Function[t, Module[{c = Select[factors[t], MatchQ[#, _Log | _lg] &]},
      If[Length[c] == 1 && FreeQ[t/First[c], _Log | _lg | _p], First[First[c]]^(t/First[c]), E^t]]] /@ terms[Expand[s]])};
    (* Whole ones over one range are put together, which needs no more than that each exists. *)
    groups[e_] := Module[{ts = terms[Expand[e]], linear, rest, sorted, left = 0},
      linear = Cases[ts, t_ /; Count[factors[t], _w] == 1 && FreeQ[DeleteCases[factors[t], _w], w]];
      rest = Total[Complement[ts, linear]];
      If[! FreeQ[rest, w], Return[e, Module]];
      sorted = GatherBy[Function[t, With[{q = First[Cases[factors[t], _w]]}, {{q[[1]], q[[3]], q[[4]]}, (t/q) q[[2]], t}]] /@ linear, First];
      Do[With[{total = Expand[Total[g[[All, 2]]]]},
          If[! isZero[total], left += With[{ends = If[g[[1, 1, 1]] === intIn, highest[total, g[[1, 1, 2]], g[[1, 1, 3]]], None]}, If[ends === None, Total[g[[All, 3]]], ends]]]], {g, sorted}];
      Expand[rest + left]];
    (* A total derivative gives the difference of its values at the ends, taken at an infinite end from a stated limit. *)
    highest[total_, lo_, hi_] := Module[{f = 0, rest = total, parts, v = ix[1], limit, x, open},
      If[! tame[total, v], Return[None, Module]];
      Do[
        open = {};
        Do[parts = byParts[t, v]; If[parts === None, AppendTo[open, t], f += parts[[1]]; AppendTo[open, parts[[2]]]], {t, terms[Expand[rest]]}];
        rest = Expand[Total[open]]; If[rest === 0, Break[]], {4}];
      If[! isZero[rest], Return[None, Module]];
      limit[t_, end_] := If[! infinite[end], t /. v -> end, Module[{c = Times @@ Select[factors[t], FreeQ[#, v] &], given},
        given = Cases[known, HoldPattern[Equal[Limit[g_, y_ -> end, ___], value_]] | HoldPattern[Equal[value_, Limit[g_, y_ -> end, ___]]] /; Expand[(g /. y -> v) - t/c] === 0 :> value];
        If[given === {}, None, c First[given]]]];
      open = Function[t, {limit[t, hi], limit[t, lo]}] /@ terms[Expand[f]];
      If[! FreeQ[open, None], None, Total[open[[All, 1]]] - Total[open[[All, 2]]]]];
    (* The sums written out. A point counts only where everything said of the terms and symbols in the step is seen to hold. *)
    written[] := Module[{heads = DeleteDuplicates@Cases[raw, c_?callQ :> If[MatchQ[Head[c], Derivative[__][_]], First[Head[c]], Head[c]], {0, Infinity}], sizes, slots, indices, inside, ranges, every, backwards, out, mixed = False, made, calls = {}, values, others, facts1, seen, agree = 0, used = {}, both, number, x, bad = None, scale},
      If[! FreeQ[sides, opaque] || ! FreeQ[raw, intIn] || infinite[Cases[raw, _[_, {_, lo_, hi_}] :> {lo, hi}, {0, Infinity}]], stop[]];
      number[positiveQ_] := RandomInteger[{1, 40}]/10 If[positiveQ, 1, RandomChoice[{1, -1}]];
      sizes = Table[Thread[usual -> Table[2 + Mod[t (2 i - 1) + (i - 1) (1 + Quotient[t, 4]), 4], {i, Length[usual]}]], {t, 0, If[usual === {}, 0, 7]}];
      (* A sum that would run backwards means nothing: it shows no fault, and what holds without it isn't said to hold. *)
      ranges = DeleteDuplicates@Cases[raw, _[_, {_, lo_, hi_}] /; FreeQ[{lo, hi}, Alternatives @@ bound] :> hi - lo + 1, {0, Infinity}];
      (* Numbers that the context rules out, as t > T where t < T is given, say nothing about the step. *)
      sizes = Select[DeleteDuplicates[sizes], FreeQ[Quiet[Select[known, FreeQ[#, _?callQ] && ! FreeQ[#, Alternatives @@ usual] &] /. #], False] &]; every = Length[sizes];
      sizes = Select[sizes, AllTrue[ranges /. #, TrueQ[# >= 0] &] &];
      backwards = Length[sizes] < every;
      (* A symbol that stands where a term has the variable of a sum is a whole number in the range of every sum. *)
      slots = DeleteDuplicates@Flatten[Cases[raw, c_?callQ :> Table[If[FreeQ[c[[i]], Alternatives @@ bound], Nothing, {Head[c], i}], {i, Length[c]}], {0, Infinity}], 1];
      indices = Select[Complement[free, usual], Function[s, ! FreeQ[Cases[raw, c_?callQ :> Table[If[MemberQ[slots, {Head[c], i}], c[[i]], 0], {i, Length[c]}], {0, Infinity}], s] ||
        ! FreeQ[Cases[raw, _KroneckerDelta | _Equal | _Unequal | _Less | _LessEqual | _Greater | _GreaterEqual, {0, Infinity}], s]]];
      If[indices =!= {},
        inside = DeleteDuplicates@Cases[raw, _[_, {_, lo_, hi_}] /; FreeQ[{lo, hi}, Alternatives @@ bound] :> {lo, hi}, {0, Infinity}];
        sizes = MapIndexed[Function[{size, at}, With[{lo = Max[inside[[All, 1]] /. size], hi = Min[inside[[All, 2]] /. size]},
          If[IntegerQ[lo] && IntegerQ[hi] && lo <= hi, Join[size, Table[indices[[i]] -> lo + Mod[First[at] + 2 i, hi - lo + 1], {i, Length[indices]}]], Nothing]]], sizes]];
      sizes = Select[sizes, FreeQ[Quiet[Select[known, Function[f, ! FreeQ[f, Alternatives @@ Join[usual, indices]]]] /. #], False] &];
      Do[If[bad === None,
          made = out[size] = If[ListQ[out[size]], out[size], Quiet@TimeConstrained[raw /. size /. {sumIn -> Sum, proIn -> Product}, 1, $Failed]];
          If[! FreeQ[made, $Failed | Sum | Product], stop[]];
          calls = DeleteDuplicates@Cases[made, _?callQ, {0, Infinity}];
          If[Length[calls] > 60 || AnyTrue[calls, ! FreeQ[List @@ #, _?callQ] &], stop[]];
          values = Join[size, (# -> number[signs || MemberQ[positive, {Head[#], Length[#]}]]) & /@ calls];
          others = Complement[free, usual, indices, Head /@ calls, First[Head[#]] & /@ Select[calls, MatchQ[Head[#], Derivative[__][_]] &]];
          facts1 = Select[said, ! MatchQ[about[#], {_, _, _, True}] && ! FreeQ[#, Alternatives @@ Join[free, bound, heads]] &];
          seen = SelectFirst[Table[(# -> number[signs]) & /@ others, {20}], Function[a, FreeQ[Quiet[facts1 /. values /. a], False]], None];
          If[seen === None, Continue[]];
          If[! AllTrue[Quiet[facts1 /. values /. seen], TrueQ], stop[]];
          both = Quiet[N[made /. values /. seen, 30]];
          If[! AllTrue[both, NumericQ], If[signs, stop[], Continue[]]];
          scale = Max[Abs[both]];
          If[Abs[Subtract @@ both] <= 10^-15 (scale + 10^-3), agree++; mixed = mixed || ! signs; used = Union[used, {size}], bad = {values, seen, both, signs}]],
        (* Two negative terms can hide a sign, so signs are drawn several times. So are the numbers where the context leaves few sizes. *)
        {signs, {True, False}}, {size, sizes}, {If[signs, Ceiling[8/Length[sizes]], 6]}];
      Which[
        bad === None && ! backwards && agree >= 4 && Length[used] === Length[sizes], <|"agrees" -> agree, "sizes" -> DeleteDuplicates[Cases[#, (u_ -> _) /; MemberQ[usual, u]] & /@ used], "only" -> If[mixed || AllTrue[calls, MemberQ[positive, {Head[#], Length[#]}] &], "", "positive"]|>,
        (* Only positive numbers were allowed for the symbols of which nothing is said. *)
        bad =!= None && (bad[[4]] || AllTrue[Cases[bad[[1]], (c_ -> _) /; callQ[c] :> {Head[c], Length[c]}], MemberQ[real, #] &] &&
            AllTrue[bad[[2, All, 1]], Function[s, TrueQ[Quiet@Simplify[Element[s, Reals], assume]]]]),
          <|"differs" -> {Join[bad[[1]], bad[[2]]], bad[[3, 1]], bad[[3, 2]]}|>,
        True, None]];
    gap = Catch[Expand[closed[nf[raw[[1]]]] - closed[nf[raw[[2]]]]], "quodRules"];
    If[gap === None, Throw[written[], "quodRules"]];
    gap = groups[gap];
    (* Ends that differ by a whole number: the terms between them are written out. *)
    Do[
      ends = DeleteDuplicates@Cases[gap, p[{sumIn}, body, {q_}] :> q, {0, Infinity}];
      Do[With[{base = First[SortBy[Select[ends, IntegerQ[Expand[# - end]] &], Expand[# - end] &]]}, {k = Expand[end - base]},
          If[0 < k <= 12, gap = Expand[gap /. p[{sumIn}, body, {end}] -> p[{sumIn}, body, {base}] + Sum[tidy[body /. ix[1] -> base + j], {j, 1, k}]]]], {end, ends}],
      {body, DeleteDuplicates@Cases[gap, p[{sumIn}, b_, _] :> b, {0, Infinity}]}];
    If[isZero[gap], <|"proved" -> True|>, written[]], "quodRules"]];

(* A step with sums, products, tables or matrices up to a size that is only a letter, worked out for a few small sizes with random
   numbers and matrices for the rest. For what quodRules does not reach: logarithms of terms, matrices, products over tensor factors.
   sides is Hold[left, right] with the definitions put in, and facts are the parts of what is assumed, each as a Hold. A test
   counts only where everything that is said is seen to hold.
   Gives <|"differs" -> {values, left, right}|>, <|"agrees" -> tests, "sizes" -> {rules, ...}, "only" -> text|> or None. *)
quodSmall[sidesIn_Hold, factsIn_List, seconds_] := Module[
  {symHead, dummy, letters, called, kron, counters, sides = sidesIn, facts, swaps, limits, bound, sizes, matrices, tuples, fits, ofSizes, others, heads, stated, open, val, worth, general, keys, number, kindOf, put, both, met, nonneg = {},
   agree = 0, used = {}, bad = None, only = "", signed = False, drawn = 0, turn = 0, stopAt = AbsoluteTime[] + seconds, made, l, r, size, kind, try, seen, scale, x, h, e, f, a, b, n, c, v, i, k, t},
  symHead = Head[Unevaluated[dummy]];
  letters[x_] := DeleteDuplicates@Cases[x, s_ /; Head[Unevaluated[s]] === symHead && ! NumericQ[s] && ! NameQ["System`" <> ToString[Unevaluated[s]]], {0, Infinity}];
  facts = factsIn //. {a___, Hold[And[x_, y__]], b___} :> {a, Hold[x], Hold[And[y]], b} //. Hold[And[x_]] :> Hold[x];
  facts = Join @@ Replace[facts, {Hold[Element[{x__} | Verbatim[Alternatives][x__], d_]] :> List @@ (Function[y, Hold[Element[y, d]], HoldAll] /@ Hold[x]), f_ :> {f}}, {1}];
  (* Asked of the parts of held expressions, so nothing is worked out for it. *)
  called = Function[c, With[{h = Head[Unevaluated[c]]}, Head[h] === symHead && ! NameQ["System`" <> ToString[h]]], HoldAll];
  kron[x_] := x; kron[x__] := KroneckerProduct[x];
  Catch[
    counters[] := DeleteDuplicates[Join @@ Cases[sides, (Sum | Product | Table)[_, ranges__] :> Cases[Hold[ranges], {v_, __} :> v, {1}], {0, Infinity}]];
    (* A relation that is given for a whole expression in the step, as |psi|^2 == ..., is put in for it. One for x[i] with a counter i is
       said of every i. *)
    swaps = Cases[facts, Hold[Equal[a_, b_]] /; ! AtomQ[Unevaluated[a]] && letters[Hold[a]] =!= {} && ! IntersectingQ[letters[Hold[a]], counters[]] && FreeQ[Hold[b], HoldPattern[a]] && ! FreeQ[sides, HoldPattern[a]] :> {HoldPattern[a] :> b, Hold[a], Hold[b]}];
    If[swaps =!= {},
      sides = Nest[# /. swaps[[All, 1]] &, sides, Length[swaps]];
      facts = DeleteCases[facts, Hold[Equal[a_, _]] /; MemberQ[swaps[[All, 2]], Hold[a]]];
      (* Values for it have to exist: |psi|^2 can be any number from 0 on. *)
      nonneg = Cases[swaps, {_, Hold[Abs[_] | Power[Abs[_], _]], Hold[b_]} :> Hold[b]];
      (* It is free to take them only where nothing else in the step speaks of the same function or number. *)
      If[! AllTrue[swaps, With[{of = Replace[#[[2]], Hold[Abs[y_] | Power[Abs[y_], 2]] :> Hold[y]]},
          called @@ of && FreeQ[sides, Head @@ of] || of =!= #[[2]] && Head @@ of === symHead && FreeQ[sides, First[of]]] &], Throw[None, "quodSmall"]]];
    If[! FreeQ[sides, Integrate | NIntegrate | Limit | Series | D | Derivative | DSolve | Solve | Grad | Div | Curl | Laplacian | DiracDelta | DirectedInfinity | Infinity | Distributed], Throw[None, "quodSmall"]];
    bound = counters[];
    If[AnyTrue[bound, Head[#] =!= symHead &], Throw[None, "quodSmall"]];
    matrices = Cases[facts, Hold[Element[x_, Matrices[{a_, b_}, field_: Complexes]]] :> ({#, Hold[a, b], field} & /@ If[MemberQ[{Alternatives, List}, Head[x]], List @@ x, {x}])];
    matrices = Select[Join @@ matrices, ! FreeQ[sides, First[#]] &];
    If[! FreeQ[facts, Vectors], Throw[None, "quodSmall"]];
    limits = Complement[letters[{Cases[sides, (Sum | Product | Table)[_, ranges__] :> Cases[Hold[ranges], {_, more__} | {more__} :> Hold[more], {1}], {0, Infinity}],
      Cases[sides, MatrixPower[_, n_] | IdentityMatrix[n_] :> Hold[n], {0, Infinity}], matrices[[All, 2]]}], bound];
    If[limits === {}, Throw[None, "quodSmall"]];
    (* A letter that a counter is compared with is a place among its values. *)
    sizes = Union[limits, Complement[letters[Cases[sides, c : (KroneckerDelta | DiscreteDelta | Equal | Unequal)[___] /; IntersectingQ[letters[Hold[c]], bound] :> Hold[c], {0, Infinity}] /.
      c_ /; called[c] :> 0], bound], Intersection[Complement[letters[sides], bound], letters[Cases[facts, Hold[Element[x_, Integers | PositiveIntegers | NonNegativeIntegers]] :> Hold[x]]]]];
    If[Length[sizes] > 4 || IntersectingQ[sizes, matrices[[All, 1]]], Throw[None, "quodSmall"]];
    (* For each size its first values, each with the others as small as they may be. *)
    ofSizes = Select[facts, letters[#] =!= {} && SubsetQ[sizes, letters[#]] && FreeQ[#, c_ /; called[c]] &];
    fits[t_] := AllTrue[ofSizes, TrueQ[Quiet[ReleaseHold[# /. t]]] &];
    tuples = SortBy[Select[Thread[sizes -> #] & /@ Tuples[Range[4], Length[sizes]], fits], {Total[Last /@ #] &}];
    tuples = DeleteDuplicates@DeleteMissing[Flatten[Table[SelectFirst[tuples, (v /. #) === k &], {k, If[Length[sizes] == 1, 4, 3]}, {v, sizes}], 1]];
    If[! AllTrue[limits, Function[v, Max[Append[v /. tuples, 0]] >= 3 || AllTrue[Range[Max[Append[v /. tuples, 0]] + 1, 12], Function[k, NoneTrue[Tuples[Range[4], Length[sizes] - 1], fits[Join[{v -> k}, Thread[DeleteCases[sizes, v] -> #]]] &]]]]],
      Throw[None, "quodSmall"]];
    facts = DeleteCases[facts, f_ /; MemberQ[ofSizes, f] || MatchQ[f, Hold[Element[_, _Matrices]]]];
    heads = DeleteDuplicates@Cases[{sides, nonneg}, c_ /; called[c] :> Head[Unevaluated[c]], {0, Infinity}];
    others = Complement[letters[{sides, nonneg}], bound, sizes, matrices[[All, 1]], heads];
    (* A size may be tied to a letter that the step does not show, as in M == 2 L. *)
    facts = Select[facts, IntersectingQ[letters[# /. h_[___] /; MemberQ[heads, h] :> h], Join[others, heads, matrices[[All, 1]]]] || ! FreeQ[#, Alternatives @@ heads] ||
      IntersectingQ[letters[#], sizes] && FreeQ[#, c_ /; called[c]] &];
    (* What the context says each is. Of the rest, positive numbers come first, and others show only how far the step reaches. *)
    stated[x_] := stated[x] = With[{doms = Cases[facts, HoldPattern[Element[y_, d_]] /; ! FreeQ[Hold[y], x] :> d, {0, Infinity}],
        above = Cases[facts, Hold[(Greater | GreaterEqual)[more__]] | Hold[(Less | LessEqual)[less__]] :> Join[Hold[more], Reverse[Hold[less]]], {1}],
        is = Function[y, y === x || Head[y] === x]},
      Which[
        MemberQ[doms, Integers | PositiveIntegers | NonNegativeIntegers], "integer",
        AnyTrue[above, MatchQ[List @@ #, {___, _?is, ___, _?NonNegative, ___}] &], "positive",
        MemberQ[doms, Complexes], "complex",
        MemberQ[doms, Reals] || AnyTrue[above, AnyTrue[List @@ #, is] &], "real",
        doms =!= {}, "positive", True, None]];
    open = Select[Join[others, heads], stated[#] === None &];
    number["positive"] := RandomInteger[{1, 400}]/100;
    number["integer"] := RandomInteger[{1, 6}];
    (* Signs drawn at random might leave out the ones that matter, as two negative numbers in a logarithm of a product. So from test to
       test all are negative, then every other one, then the rest. Where that meets no condition, they are random. *)
    number["real"] := (signed = True; drawn++; Which[turn === 1, -1, turn === 2, (-1)^drawn, turn === 3, -(-1)^drawn, True, RandomChoice[{1, -1}]] number["positive"]);
    number["complex"] := number["real"] + I number["real"];
    kindOf[x_] := Which[stated[x] === "integer", "integer", kind === "positive", "positive", stated[x] =!= None, stated[x], kind === "stated", "positive", True, kind];
    (* Said of p[i] with an i that stands for no value in the step, it is said of every i. *)
    general[f_] := Complement[letters[f], Join[others, heads, sizes, matrices[[All, 1]], DeleteDuplicates@Cases[f, {v_, __} /; Head[v] === symHead :> v, {0, Infinity}]]];
    Do[
      (* Where the context does not say what a quantity is, the step has to hold for real numbers of either sign, or it stays open. *)
      If[bad === None && (kind =!= "real" || only =!= ""),
        signed = False;
        Do[
          If[AbsoluteTime[] > stopAt || bad =!= None, Break[]];
          seen = False;
          If[i > 2 && ! signed, Break[]];
          Do[
            Clear[val]; keys = {}; drawn = 0; turn = If[try <= 8, 1 + Mod[2 First[FirstPosition[tuples, size, {1}, {1}, Heads -> False]] + i, 3], 0];
            val[h_][args__?NumericQ] := (keys = Union[keys, {{h, {args}}}]; val[h][args] = number[kindOf[h]]);
            worth = (# -> number[kindOf[#]]) & /@ others;
            worth = Join[worth, Function[m, With[{dim = ReleaseHold[m[[2]] /. size /. Hold -> List]},
              If[! MatchQ[dim, {_Integer, _Integer}] || Max[dim] > 16, Throw[None, "quodSmall"]];
              First[m] -> Table[number[If[kind === "positive", "positive", If[m[[3]] === Reals, "real", "complex"]]], {dim[[1]]}, {dim[[2]]}]]] /@ matrices];
            put[e_] := Quiet[N[ReleaseHold[e /. size /. (Function[h, h[args___] :> val[h][args]] /@ heads) /. worth /. KroneckerProduct -> kron], 30]];
            both = Quiet@TimeConstrained[{put[Extract[sides, {1}, Hold]], put[Extract[sides, {2}, Hold]], put /@ nonneg}, Max[0.1, Min[4, stopAt - AbsoluteTime[]]], $Failed];
            If[both === $Failed, Break[]];
            met = Function[f, Module[{free = general[f], calls},
                If[free === {}, put[f],
                  calls = DeleteDuplicates@Cases[f, c : h_[args__] /; MemberQ[heads, h] && ! FreeQ[Hold[args], Alternatives @@ free] :> {h, {args}}, {0, Infinity}];
                  If[Length[calls] == 1 && Complement[free, calls[[1, 2]]] === {} && DuplicateFreeQ[calls[[1, 2]]],
                    With[{h0 = calls[[1, 1]], names = calls[[1, 2]]}, And @@ (put[f /. Thread[names -> #]] & /@ Cases[keys, {h0, k_} /; Length[k] === Length[names] :> k])],
                    None]]]] /@ facts;
            If[MemberQ[met, False], Continue[]];
            If[! AllTrue[met, TrueQ], Throw[None, "quodSmall"]];
            {l, r} = both[[{1, 2}]];
            If[Dimensions[l] =!= Dimensions[r], Throw[None, "quodSmall"]];
            (* As the logarithm of a difference of two terms that were drawn alike. *)
            If[! AllTrue[Flatten[{l, r}], NumericQ], Continue[]];
            scale = Max[Abs[Flatten[{l, r}]]];
            If[With[{gap = Max[Abs[Flatten[{l - r}]]]}, TrueQ[gap == 0 || gap <= 10^-12 scale]], agree++; seen = True,
              Which[
                kind === "complex", only = "real",
                kind === "real", Throw[None, "quodSmall"],
                AllTrue[Last[both], TrueQ[Abs[Im[#]] < 10^-20 && Re[#] >= 0] &],
                  bad = {Join[size, Select[worth, ! ListQ[Last[#]] &], (With[{h1 = First[#], a1 = Last[#]}, h1 @@ a1 -> val[h1] @@ a1]) & /@ keys], l, r},
                True, Throw[None, "quodSmall"]]];
            Break[],
            {try, 40}];
          If[seen, used = Union[used, {size}]],
          {size, tuples}, {i, If[Length[tuples] < 3, 4, 2]}]],
      {kind, If[open === {}, {"positive", "stated"}, {"positive", "stated", "complex", "real"}]}];
    Which[
      bad =!= None, <|"differs" -> bad, "matrices" -> matrices[[All, 1]]|>,
      agree >= 4 && Length[used] === Length[tuples], <|"agrees" -> agree, "sizes" -> tuples, "only" -> only|>,
      True, None], "quodSmall"]];

(* A step about vectors and matrices known only by name, tested in concrete examples of small size. Everything the context says is
   made true first: each object is drawn from several kinds (any numbers, positive ones, rows that sum to 1, Hermitian, unitary, ...)
   until what is said of it alone holds, and a relation between several, such as v == r + c T . v or A . v == l v, is solved for one of
   them in which it is linear. An example in which something stated fails is not used, so one that breaks the step refutes it.
   Infinite sums and limits are followed until they settle, and an example in which one does not settle is left out. A derivative by a
   vector or a matrix is a difference quotient, with 50 digits. "sides" holds an equation's two sides or one claim.
   Gives <|"differs" -> {point, left, right}, "unread" -> facts|>, <|"agrees" -> examples, "sizes" -> sizes, "unsettled" -> number|>,
   <|"layout" -> True|> where the sides are each other's transpose and a derivative is among them, or None. *)
quodWorlds[sidesIn_Hold, factsIn_List, seconds_] := Module[
  {symHead, dummy, letters, called, facts, objects = {}, sizes, scalars, names, keyOf, value, put, sides, bound, shapeOf, ofSizes, tuples, styles, style, draw, number, matrix, vector, is, about, joint,
   truth, allTrue, wDot, wPlus, wTimes, wPower, wOf, wTurn, wNorm, wRaise, raised, wSum, wLimit, wSlope, sumOver, limitOf, slopeOf, isTerm, isColumn, guessed = {}, extent, heads, endless, peaks, places, term, tail, drawnTerm, best, sized, chains, inner, ends, ordered, rowOf, plainOf, numbers, evaluate, relation, basis, repair, satisfy, unsettled = 0, settled, slopes, wanted, agree = 0, used = {}, bad = None, layout = False, stopAt = AbsoluteTime[] + seconds,
   round, near, flat, unsaid, fields, plainly = False, runAll, size, drawn, unread, l, r, got, try, order, linked, kinds, place, fact, name, kind, o, p, x, y, a, b, c, d, e, f, g, h, i, j, k, m, n, q, s, t, u, v, w, z},
  symHead = Head[Unevaluated[dummy]];
  letters[z_] := DeleteDuplicates@Cases[z, s_ /; Head[Unevaluated[s]] === symHead && Unevaluated[s] =!= quodHas && ! NumericQ[s] && ! NameQ["System`" <> ToString[Unevaluated[s]]], {0, Infinity}, Heads -> True];
  called = Function[c, With[{h = Head[Unevaluated[c]]}, h =!= quodHas && Head[h] === symHead && ! NameQ["System`" <> ToString[h]] || ! AtomQ[h]], HoldAll];
  (* Whether an expression is the name, a number times it, or a sum with it in it; and whether it is a column made of some of these names. *)
  isTerm[Hold[x_], name_] := Unevaluated[x] === name || MatchQ[Hold[x], Hold[HoldPattern[Times[___, y_, ___]]] | Hold[HoldPattern[Plus[___, y_, ___]]] /; Hold[y] === Hold[name]];
  isColumn[Hold[x_], some_] := Which[
    AtomQ[Unevaluated[x]], MemberQ[some, x],
    Head[Unevaluated[x]] === Dot, isColumn[Last[Hold /@ Hold[x] /. Hold[Hold[HoldPattern[Dot[y__]]]] :> Hold /@ Hold[y]], some],
    MemberQ[{Times, Plus}, Head[Unevaluated[x]]], AnyTrue[List @@ (Hold[x] /. Hold[_[y__]] :> (Hold /@ Hold[y])), isColumn[#, some] &],
    True, False];
  Catch[
    If[! FreeQ[sidesIn, Integrate | NIntegrate | Series | SeriesData | Derivative | DSolve | Solve | Div | Curl | Laplacian | DiracDelta | NonCommutativeMultiply | Commutator | Anticommutator | Distributed | _Real], Throw[None, "quodWorlds"]];
    facts = factsIn //. {u___, Hold[And[x_, y__]], v___} :> {u, Hold[x], Hold[And[y]], v} //. Hold[And[x_]] :> Hold[x];
    facts = Join @@ Replace[facts, {Hold[Element[{x__} | Verbatim[Alternatives][x__], d_]] :> List @@ (Function[y, Hold[Element[y, d]], HoldAll] /@ Hold[x]), f_ :> {f}}, {1}];
    shapeOf = Join[
      Cases[facts, Hold[Element[x_, Vectors[{n_} | n_, field_: Complexes]]] :> {x, "vector", Hold[n], field}],
      Cases[facts, Hold[Element[x_, Matrices[{a_, b_}, field_: Complexes, ___]]] :> {x, "matrix", Hold[a, b], field}]];
    shapeOf = DeleteDuplicatesBy[shapeOf, First];
    (* Those of which nothing says whether the entries are real. A unitary or Hermitian matrix is complex. *)
    fields = Complement[Join[Cases[facts, Hold[Element[x_, Vectors[_]]] :> x], Cases[facts, Hold[Element[x_, Matrices[_]]] :> x]], Cases[facts, Hold[quodHas["unitary" | "hermitian" | "antihermitian" | "normal", x_]] :> x]];
    If[! AllTrue[shapeOf[[All, 1]], Head[#] === symHead &], Throw[None, "quodWorlds"]];
    (* Without a word on what A and v are, A . v tells. What only ever comes last in a product, or stands in a sum with such, is tested as
       a vector: a relation linear in it holds for a matrix as soon as it holds for every column. All get one size. *)
    If[shapeOf === {},
      chains = Cases[{sidesIn, facts}, HoldPattern[Dot[x__]] :> (Hold /@ Hold[x] /. Hold[y___] :> {y}), {0, Infinity}];
      chains = chains /. {Hold[x___]} :> {x};
      inner = letters[Join[Most /@ chains, Cases[{sidesIn, facts}, (MatrixPower | Inverse | Det | Tr | MatrixExp)[x_, ___] :> Hold[x], {0, Infinity}]]];
      inner = Select[inner, Function[name, AnyTrue[Join[Join @@ (Most /@ chains), Cases[{sidesIn, facts}, (MatrixPower | Inverse | Det | Tr | MatrixExp)[x_, ___] :> Hold[x], {0, Infinity}]], isTerm[#, name] &]]];
      ends = Select[Complement[letters[Last /@ chains], inner], Function[name, AnyTrue[Last /@ chains, isTerm[#, name] &]]];
      Do[ends = Union[ends, Select[Complement[letters[{sidesIn, facts}], inner, ends], Function[name,
        AnyTrue[Cases[{sidesIn, facts}, HoldPattern[Plus[x__]] | HoldPattern[(Equal | Less | LessEqual | Greater | GreaterEqual)[x__]] :> List @@ (Hold /@ Hold[x]), {0, Infinity}] ~Join~ {If[Length[sidesIn] == 2, List @@ (Hold /@ sidesIn), {}]},
          Function[terms, MemberQ[terms, Hold[name]] && AnyTrue[terms, isColumn[#, ends] &]]]]]], {3}];
      ordered = ! FreeQ[Cases[{sidesIn, facts}, (Less | LessEqual | Greater | GreaterEqual)[x__] :> Hold[x], {0, Infinity}], Alternatives @@ Join[inner, ends]];
      If[inner =!= {} && ends =!= {} && Length[inner] + Length[ends] <= 8,
        sized = First[Cases[{sidesIn, facts}, HoldPattern[IdentityMatrix[n_]] /; Head[Unevaluated[n]] === symHead :> n, {0, Infinity}], extent];
        guessed = With[{n = sized, field = If[ordered, Reals, Complexes]}, Join[{#, "matrix", Hold[n, n], field} & /@ inner, {#, "vector", Hold[n], field} & /@ ends]];
        shapeOf = guessed; fields = Complement[shapeOf[[All, 1]], Cases[facts, Hold[quodHas["unitary" | "hermitian" | "antihermitian" | "normal", x_]] :> x]]]];
    sizes = letters[shapeOf[[All, 3]]];
    bound = DeleteDuplicates[Join @@ Join[
      Cases[{sidesIn, facts}, (Sum | Product | Table)[_, ranges__] :> Cases[Hold[ranges], {v_, __} :> v, {1}], {0, Infinity}],
      Cases[{sidesIn, facts}, HoldPattern[Limit[_, v_ -> _, ___]] :> {v}, {0, Infinity}], Cases[{sidesIn, facts}, Verbatim[Function][v_, _] :> letters[Hold[v]], {0, Infinity}]]];
    (* What the step speaks of, and what the context ties to that. Facts about other things do not matter here. *)
    linked = Complement[letters[sidesIn], bound];
    facts = DeleteCases[facts, Hold[Element[_, _Vectors]] | Hold[Element[_, Matrices[_] | Matrices[_, _]]]];
    linked = FixedPoint[Function[known, Union[known, Sequence @@ Select[Complement[letters[#], bound] & /@ facts, IntersectingQ[#, Complement[known, sizes]] &]]], linked, 6];
    facts = Select[facts, SubsetQ[linked, Complement[letters[#], bound]] &];
    shapeOf = Select[shapeOf, MemberQ[linked, First[#]] &];
    (* Terms known only by name, as r[t + k + 1] in a sum without an end, are tried with numbers that are zero from some place on. *)
    heads = DeleteDuplicates@Cases[{sidesIn, facts}, c_ /; called[c] :> Head[Unevaluated[c]], {0, Infinity}];
    endless = heads =!= {} && ! FreeQ[sidesIn, HoldPattern[Sum[_, ___, {_, _, Infinity}, ___]]];
    peaks = ! FreeQ[sidesIn, MaxValue | MinValue | ArgMax | ArgMin | Maximize | Minimize];
    If[heads =!= {} && ! (endless && FreeQ[facts, Alternatives @@ heads] && AllTrue[heads, Head[#] === symHead &]), Throw[None, "quodWorlds"]];
    If[shapeOf === {} && ! endless && ! peaks, Throw[None, "quodWorlds"]];
    bound = Union[bound, letters[Cases[sidesIn, (MaxValue | MinValue | ArgMax | ArgMin)[_, x_, ___] :> Hold[x], {0, Infinity}]]];
    linked = Complement[linked, bound, heads];
    places = Complement[letters[Cases[sidesIn, c_ /; called[c] || Head[Unevaluated[c]] === KroneckerDelta :> Hold[c], {0, Infinity}]], bound, heads];
    (* Numbers drawn at random are never equal, so they would only show one of the cases. *)
    If[! FreeQ[Cases[sidesIn, (If | Boole | Piecewise | Which | Switch)[c__] :> Hold[c], {0, Infinity}], (Equal | Unequal)[c__] /; Complement[letters[Hold[c]], bound] =!= {}], Throw[None, "quodWorlds"]];
    names = shapeOf[[All, 1]];
    sizes = Union[letters[shapeOf[[All, 3]]], letters[Cases[sidesIn, IdentityMatrix[n_] :> Hold[n], {0, Infinity}]]];
    sizes = Complement[sizes, names];
    scalars = Complement[linked, names, sizes, bound];
    If[Length[sizes] > 3 || Length[scalars] > 8 || Length[names] > 8, Throw[None, "quodWorlds"]];

    (* The operations of vectors and matrices. A transposed vector is a row, so that u . Transpose[v] is a matrix. What papers write in more
       than one sense, such as a number added to a matrix or the power of one, is not worked out. *)
    plainOf[rowOf[x_]] := x; plainOf[x_] := x;
    rowOf /: rowOf[x_] + rowOf[y_] := rowOf[x + y];
    wTurn[f_][rowOf[x_]] := f[x];
    wTurn[f_][x_] := Which[MatrixQ[x], f[Transpose[x]], VectorQ[x], rowOf[f[x]], True, f[x]];
    wDot[x_] := x;
    wDot[x_, y_, z__] := wDot[wDot[x, y], z];
    wDot[rowOf[x_], rowOf[_]] := Throw[None, "quodWorlds"];
    wDot[rowOf[x_], y_] := If[MatrixQ[y], rowOf[x . y], x . y];
    wDot[x_, rowOf[y_]] := If[VectorQ[x], KroneckerProduct[x, y], Throw[None, "quodWorlds"]];
    wDot[x_, y_] := If[ListQ[x] && ListQ[y], x . y, Throw[None, "quodWorlds"]];
    wPlus[x___] := With[{all = DeleteCases[{x}, _?(NumericQ[#] && # == 0 &)]}, Which[
      NoneTrue[all, ListQ[#] || Head[#] === rowOf &], Plus @@ all,
      Length[DeleteDuplicates[{Head[#], Dimensions[plainOf[#]]} & /@ all]] == 1, If[Head[First[all]] === rowOf, rowOf[Total[plainOf /@ all]], Total[all]],
      True, Throw[None, "quodWorlds"]]];
    wTimes[x___] := With[{lists = Select[{x}, ListQ[#] || Head[#] === rowOf &], rest = Times @@ Select[{x}, ! ListQ[#] && Head[#] =!= rowOf &]}, Which[
      lists === {}, rest, Length[lists] == 1, If[Head[First[lists]] === rowOf, rowOf[rest First[First[lists]]], rest First[lists]], True, Throw[None, "quodWorlds"]]];
    wPower[x_, y_] := If[ListQ[x] || ListQ[y], Throw[None, "quodWorlds"], Power[x, y]];
    wOf[f_][x___] := If[AnyTrue[{x}, ListQ[#] || Head[#] === rowOf &], Throw[None, "quodWorlds"], f[x]];
    wNorm[x_, p___] := Norm[plainOf[x], p];
    (* Powers are kept, since a sum asks for one after the other. *)
    wRaise[m_, k_] := If[MatrixQ[m] && IntegerQ[k] && 0 <= k <= 1000, raised[m, k], MatrixPower[m, k]];
    raised[m_, 0] := IdentityMatrix[Length[m]]; raised[m_, k_] := raised[m, k] = raised[m, k - 1] . m;
    flat[x_] := Flatten[{plainOf[x]}];
    numbers[x_] := AllTrue[flat[x], NumericQ];
    settled[g_, places_List] := Module[{seen = None, next},
      Do[next = g[place]; If[! numbers[next] || Max[Abs[flat[next]]] > 10^8, Throw["unsettled", "quodWorldsOne"]];
        If[seen =!= None && Max[Abs[flat[next] - flat[seen]]] <= 10^-14 Max[1, Abs[flat[next]]], Return[next, Module]];
        seen = next, {place, places}];
      Throw["unsettled", "quodWorldsOne"]];
    (* These three keep what they are given as it stands, since it has to be worked out anew at every place. *)
    wSum = Function[Null, sumOver[Hold[##]], HoldAll];
    sumOver[Hold[body_, more__, last_List]] := sumOver[Hold[wSum[body, last], more]];
    sumOver[Hold[body_, {v_, high_}]] := sumOver[Hold[body, {v, 1, high}]];
    sumOver[Hold[body_, {v_, low_, high_}]] := Module[{term = Function[v, body], from = low, to = high, total, small = 0, next},
      If[to =!= Infinity,
        If[! IntegerQ[from] || ! IntegerQ[to] || to - from > 3000, Throw[None, "quodWorlds"]];
        Return[If[to < from, 0, wPlus @@ Table[term[place], {place, from, to}]], Module]];
      total = term[from];
      Do[next = term[from + place]; If[! numbers[next] || AbsoluteTime[] > stopAt, Break[]];
        total = wPlus[total, next];
        If[Max[Abs[flat[next]]] > 10^8, Break[]];
        If[Max[Abs[flat[next]]] <= 10^-18 Max[1, Abs[flat[total]]], small++; If[small >= 6 && place >= 40, Return[total, Module]], small = 0], {place, 900}];
      Throw["unsettled", "quodWorldsOne"]];
    wLimit = Function[Null, limitOf[Hold[##]], HoldAll];
    limitOf[Hold[body_, v_, to_]] := If[to =!= Infinity, Throw[None, "quodWorlds"], settled[Function[v, body], {60, 121, 243, 488}]];
    (* The derivative of the body by the object with this number, entry by entry. *)
    wSlope = Function[Null, slopeOf @@ (Hold /@ Hold[##]), HoldAll];
    slopeOf[Hold[body_], Hold[value[i_]]] := Module[{at = value[i], h = 10^-14, dims, rate},
      If[objects[[i, 4]] =!= Reals, Throw[None, "quodWorlds"]];
      dims = Dimensions[at];
      rate[place_] := Module[{up, down, step = Normal[SparseArray[{place -> h}, dims]]},
        value[i] = at + step; up = plainOf[body]; value[i] = at - step; down = plainOf[body]; value[i] = at; (up - down)/(2 h)];
      If[dims === {}, Throw[None, "quodWorlds"]];
      With[{all = Table[rate[place], {place, Tuples[Range /@ dims]}]},
        If[ListQ[First[all]], If[Length[dims] == 1, Transpose[all], Throw[None, "quodWorlds"]], ArrayReshape[all, dims]]]];
    slopeOf[__] := Throw[None, "quodWorlds"];

    (* Every name stands for a stored value, so that a derivative can move it. *)
    objects = Join[shapeOf, {#, "scalar", Hold[], None} & /@ scalars, {#, "size", Hold[], Integers} & /@ sizes];
    keyOf = Association[MapIndexed[First[#1] -> First[#2] &, objects]];
    (* The terms of an endless sum end in zeros, or in one number that stays: a[1] is the sum of a[i] - a[i + 1] only for the first. *)
    tail[h_, now_] := tail[h, now] = If[OddQ[now], number["real"], 0];
    drawnTerm[h_, now_, at___] := drawnTerm[h, now, at] = If[Max[at] > 9, tail[h, now], number["real"]];
    term[h_][at___] := drawnTerm[h, round, at];
    (* Several places can share a greatest value, and then the one named need not be the one that Wolfram gives. *)
    best[h_][f_, x_, more___] := With[{at = h[f, x, more], top = If[h === ArgMax, MaxValue, MinValue][f, x, more]}, If[! NumericQ[top], $Failed,
      With[{others = DeleteDuplicates[Solve[f == top, x, Reals]]}, If[MatchQ[others, {{_ -> _?NumericQ}}], at, $Failed]]]];
    put[e_] := e //. (h_[at___] /; MemberQ[heads, h] :> term[h][at]) //. {HoldPattern[Grad[f_, x_]] :> wSlope[f, x], HoldPattern[D[f_, {x_}]] :> wSlope[f, x], HoldPattern[D[f_, x_]] /; Head[Unevaluated[x]] === symHead :> wSlope[f, x],
         HoldPattern[Limit[f_, x_ -> to_, ___]] :> wLimit[f, x, to], HoldPattern[Sum[f_, ranges__List]] :> wSum[f, ranges]} /.
        {Plus -> wPlus, Times -> wTimes, Power -> wPower, Dot -> wDot, Transpose -> wTurn[Identity], ConjugateTranspose -> wTurn[Conjugate], Norm -> wNorm, MatrixPower -> wRaise, ArgMax -> best[ArgMax], ArgMin -> best[ArgMin],
         (h : Exp | Log | Sqrt | Abs | Sin | Cos | Tan | Sinh | Cosh | Tanh) :> wOf[h]} /. Table[With[{n = i, name = objects[[i, 1]]}, HoldPattern[name] :> value[n]], {i, Length[objects]}];
    sides = Table[Extract[put[sidesIn], {i}, Hold], {i, Length[sidesIn]}];
    (* A derivative by something else than a name, as by x[j]. *)
    If[! FreeQ[sides, D | Grad], Throw[None, "quodWorlds"]];
    slopes = ! FreeQ[sides, HoldPattern[wSlope]];
    facts = {#, put[#], Complement[letters[#], bound, sizes]} & /@ facts;

    (* Whether something stated holds: True, False, or None where that cannot be worked out. *)
    near[x_, y_] := With[{one = flat[x], two = flat[y]}, Length[one] == Length[two] && Max[Abs[one - two]] <= 10^-10 Max[1, Abs[one], Abs[two]]];
    is["hermitian"][m_] := near[m, ConjugateTranspose[m]]; is["antihermitian"][m_] := near[m, -ConjugateTranspose[m]];
    is["symmetric"][m_] := near[m, Transpose[m]]; is["antisymmetric"][m_] := near[m, -Transpose[m]];
    is["unitary"][m_] := near[ConjugateTranspose[m] . m, IdentityMatrix[Length[m]]]; is["orthogonal"][m_] := near[Im[m], 0 m] && near[Transpose[m] . m, IdentityMatrix[Length[m]]];
    is["pd"][m_] := is["hermitian"][m] && Min[Re[Eigenvalues[m]]] > 10^-8; is["psd"][m_] := is["hermitian"][m] && Min[Re[Eigenvalues[m]]] > -10^-12;
    is["diagonal"][m_] := near[m, DiagonalMatrix[Diagonal[m]]]; is["normal"][m_] := near[m . ConjugateTranspose[m], ConjugateTranspose[m] . m];
    is["invertible"][m_] := Abs[Det[m]] > 10^-8;
    is[_][_] := None;
    truth[True] = True; truth[False] = False;
    truth[x_List] := With[{all = truth /@ Flatten[x]}, Which[MemberQ[all, False], False, MemberQ[all, None], None, True, True]];
    truth[(And)[x__]] := truth[{x}];
    truth[Element[x_, d_]] := Which[! numbers[x], None, d === Reals, near[Im[flat[x]], 0 flat[x]], d === Complexes, True, d === Integers, AllTrue[flat[x], IntegerQ], True, None];
    truth[Element[m_, Matrices[_, _, how_]]] := Which[Head[how] === Hermitian, is["hermitian"][m], Head[how] === Symmetric, is["symmetric"][m], Head[how] === Antisymmetric, is["antisymmetric"][m], True, None];
    truth[quodHas[p_, m_]] := If[MatrixQ[m, NumericQ] && Equal @@ Dimensions[m], is[p][m], None];
    truth[(h : Equal | Unequal | Less | LessEqual | Greater | GreaterEqual)[x_, y_]] := Module[{one = flat[x], two = flat[y], gap, scale},
      If[! numbers[one] || ! numbers[two], Return[None, Module]];
      If[Length[one] =!= Length[two], Which[Length[two] == 1, two = ConstantArray[First[two], Length[one]], Length[one] == 1, one = ConstantArray[First[one], Length[two]], True, Return[None, Module]]];
      scale = 10^-10 Max[1, Abs[one], Abs[two]]; gap = one - two;
      If[MatchQ[h, Equal], Return[Max[Abs[gap]] <= scale, Module]];
      If[MatchQ[h, Unequal], Return[Max[Abs[gap]] > scale, Module]];
      If[Max[Abs[Im[gap]]] > scale, Return[None, Module]];
      AllTrue[Re[gap], Switch[h, Less, # < -scale &, LessEqual, # <= scale &, Greater, # > scale &, _, # >= -scale &]]];
    truth[HoldPattern[Inequality[x_, h_, y_]]] := truth[h[x, y]]; truth[HoldPattern[Inequality[x_, h_, y_, more__]]] := truth[{h[x, y], Inequality[y, more]}];
    truth[(h : Less | LessEqual | Greater | GreaterEqual | Equal)[x_, y_, z__]] := truth[{h[x, y], h[y, z]}];
    truth[_] := None;
    evaluate[h_Hold] := Quiet[ReleaseHold[h]];
    about[i_] := Select[facts, #[[3]] === {objects[[i, 1]]} &];

    (* The kinds of numbers, vectors and matrices. *)
    number["real"] := RandomChoice[{1, -1}] RandomInteger[{5, 150}]/50; number["positive"] := RandomInteger[{5, 150}]/50; number["part"] := RandomInteger[{5, 90}]/100; number["minus"] := -number["part"];
    number["negative"] := -number["positive"]; number["integer"] := RandomInteger[{1, 6}]; number["complex"] := number["real"] + I number["real"];
    number["phase"] := Exp[I number["real"]]; number["above"] := 1 + number["positive"];
    vector["any", n_, f_] := Table[number[f], {n}]; vector["positive", n_, _] := Table[number["positive"], {n}];
    vector["unit", n_, f_] := With[{v = vector["any", n, f]}, v/Sqrt[Conjugate[v] . v]]; vector["parts", n_, _] := With[{v = vector["positive", n, Reals]}, v/Total[v]];
    matrix["any", {a_, b_}, f_] := Table[number[f], {a}, {b}]; matrix["positive", {a_, b_}, _] := Table[number["positive"], {a}, {b}];
    matrix["rows", {a_, b_}, _] := Table[vector["parts", b, Reals], {a}]; matrix["columns", {a_, b_}, _] := Transpose[matrix["rows", {b, a}, Reals]];
    matrix["small", d_, f_] := matrix["any", d, f]/(4 Max[d]);
    matrix["hermitian", {a_, a_}, f_] := With[{m = matrix["any", {a, a}, f]}, (m + ConjugateTranspose[m])/2]; matrix["symmetric", {a_, a_}, f_] := With[{m = matrix["any", {a, a}, f]}, (m + Transpose[m])/2];
    matrix["antihermitian", {a_, a_}, f_] := With[{m = matrix["any", {a, a}, f]}, (m - ConjugateTranspose[m])/2]; matrix["antisymmetric", {a_, a_}, f_] := With[{m = matrix["any", {a, a}, f]}, (m - Transpose[m])/2];
    matrix["pd", {a_, a_}, f_] := With[{m = matrix["any", {a, a}, f]}, m . ConjugateTranspose[m]/a + IdentityMatrix[a]/5]; matrix["state", {a_, a_}, f_] := With[{m = matrix["pd", {a, a}, f]}, m/Tr[m]];
    matrix["unitary", {a_, a_}, f_] := With[{m = matrix["antihermitian", {a, a}, f]}, Inverse[IdentityMatrix[a] + m] . (IdentityMatrix[a] - m)];
    matrix["diagonal", {a_, a_}, f_] := DiagonalMatrix[vector["any", a, f]]; matrix["diagonalpositive", {a_, a_}, _] := DiagonalMatrix[vector["positive", a, Reals]];
    matrix["projector", {a_, a_}, f_] := With[{v = vector["any", a, f]}, KroneckerProduct[v, Conjugate[v]]/(v . Conjugate[v])];
    matrix[_, _, _] := None;
    kinds["matrix"] = {"any", "rows", "positive", "small", "hermitian", "symmetric", "pd", "unitary", "diagonal", "diagonalpositive", "state", "columns", "antihermitian", "antisymmetric", "projector"};
    kinds["vector"] = {"any", "positive", "unit", "parts"}; kinds["scalar"] = {"real", "part", "positive", "negative", "minus", "integer", "complex", "phase", "above"};
    draw[i_, kind_] := Module[{o = objects[[i]], field, dims},
      field = If[o[[4]] === Reals, "real", "complex"];
      dims = Table[evaluate[Extract[put[o[[3]]], {k}, Hold]], {k, Length[o[[3]]]}];
      If[shapeOf === {}, Identity, N[#, 50] &][Switch[o[[2]], "scalar", number[kind], "vector", vector[kind, First[dims], field], _, matrix[kind, dims, field]]]];
    allTrue[some_] := AllTrue[some, truth[evaluate[#[[2]]]] =!= False &];
    styles[i_, dims_] := styles[i, dims, plainly];
    styles[i_, dims_, plain_] := styles[i, dims, plain] = Module[{all = If[plain && MemberQ[unsaid, i] && objects[[i, 2]] === "scalar", {"positive", "above", "part", "integer"}, kinds[objects[[i, 2]]]], mine = about[i], good},
      good = Select[all, Function[kind, AnyTrue[Range[4], (value[i] = draw[i, kind]; value[i] =!= None && Quiet[FreeQ[value[i], None]] && allTrue[mine]) &]]];
      (* A number of which nothing is said is taken as real. *)
      If[objects[[i, 2]] === "scalar" && ! AnyTrue[mine, ! FreeQ[First[#], Complexes] &] && IntersectingQ[good, {"real", "part", "positive", "negative", "minus", "integer", "above"}], good = DeleteCases[good, "complex" | "phase"]];
      If[MemberQ[places, objects[[i, 1]]], good = Intersection[good, {"integer"}]];
      If[good === {}, Throw[None, "quodWorlds"]]; good];

    (* A relation is made true by moving one object that enters it linearly, within the matrices of its kind. *)
    relation[h_Hold] := Replace[h, {Hold[Thread[(g : Equal | Less | LessEqual | Greater | GreaterEqual)[x_, y_]]] | Hold[(g : Equal | Less | LessEqual | Greater | GreaterEqual)[x_, y_]] :> {g, Hold[wPlus[x, wTimes[-1, y]]]}, _ -> None}];
    basis[i_] := Module[{o = objects[[i]], at = value[i], said, units, half},
      said = Cases[facts, {Hold[quodHas[p_, x_]] /; x === o[[1]], __} :> p];
      If[IntersectingQ[said, {"unitary", "orthogonal"}], Return[{}, Module]];
      If[o[[2]] === "scalar", Return[{1}, Module]];
      units = Table[Normal[SparseArray[{place -> 1}, Dimensions[at]]], {place, Tuples[Range /@ Dimensions[at]]}];
      If[o[[4]] =!= Reals, units = Join[units, I units]];
      half = Which[IntersectingQ[said, {"hermitian", "pd", "psd"}] || ! FreeQ[about[i], Hermitian], (# + ConjugateTranspose[#])/2 &, MemberQ[said, "symmetric"] || ! FreeQ[about[i], Symmetric], (# + Transpose[#])/2 &,
        MemberQ[said, "antihermitian"], (# - ConjugateTranspose[#])/2 &, MemberQ[said, "antisymmetric"], (# - Transpose[#])/2 &, MemberQ[said, "diagonal"], DiagonalMatrix[Diagonal[#]] &, True, Identity];
      DeleteCases[DeleteDuplicates[half /@ units], u_ /; Max[Abs[Flatten[{u}]]] == 0]];
    repair[fact_, i_] := Module[{how = relation[fact[[2]]], at = value[i], units, gap, from, columns, want, move, split},
      If[how === None, Return[False, Module]];
      split[x_] := With[{all = flat[x]}, If[! numbers[all], Throw["stop", "quodRepair"]]; Join[Re[all], Im[all]]];
      Catch[
        units = basis[i]; If[units === {}, Throw[False, "quodRepair"]];
        gap[x_] := (value[i] = x; split[evaluate[how[[2]]]]);
        from = gap[at];
        columns = (gap[at + #] - from) & /@ units;
        If[Max[Abs[gap[at + Total[units]] - from - Total[columns]]] > 10^-20 Max[1, Abs[from]], value[i] = at; Throw[False, "quodRepair"]];
        want = Switch[First[how], Equal, 0 from, Greater | GreaterEqual, Abs[from], _, -Abs[from]];
        If[First[how] =!= Equal, want = MapAt[0 # &, want, {(Length[from]/2 + 1) ;;}]];
        columns = Transpose[columns];
        move = Quiet[PseudoInverse[columns, Tolerance -> 10^-20] . (want - from)];
        If[! AllTrue[move, NumericQ] || Max[Abs[columns . move + from - want]] > 10^-18 Max[1, Abs[from]], value[i] = at; Throw[False, "quodRepair"]];
        value[i] = at + move . units;
        (* The zero vector solves A . v == l v, but that shows nothing. *)
        If[Max[Abs[flat[value[i]]]] < 10^-12 || Max[Abs[flat[value[i]]]] > 10^4, value[i] = at; Throw[False, "quodRepair"]];
        True, "quodRepair"] /. "stop" :> (value[i] = at; False)];
    satisfy[] := Module[{fixed = {}, mine, open},
      Do[mine = Lookup[keyOf, fact[[3]]];
        If[truth[evaluate[fact[[2]]]] === False,
          open = SortBy[RandomSample[Complement[mine, fixed]], If[MatchQ[fact[[1]], Hold[Equal[a_, _] | Equal[_, a_]] /; a === objects[[#, 1]]], 0, 1] &];
          If[! AnyTrue[open, repair[fact, #] &], Return[False, Module]]];
        fixed = Union[fixed, mine], {fact, order}];
      allTrue[facts]];
    joint = Select[facts, Length[#[[3]]] > 1 &];

    (* The smallest sizes the conditions allow, not all alike where there are several. *)
    ofSizes = Select[facts, #[[3]] === {} && letters[#[[1]]] =!= {} &];
    facts = Complement[facts, ofSizes];
    tuples = Select[If[sizes === {}, {{}}, SortBy[Tuples[Range[2, 6], Length[sizes]], {Max[#], -Length[DeleteDuplicates[#]]} &]], Function[t,
      Do[value[keyOf[sizes[[j]]]] = t[[j]], {j, Length[sizes]}]; AllTrue[ofSizes, truth[evaluate[#[[2]]]] =!= False &]]];
    tuples = Take[tuples, UpTo[If[Length[sizes] > 1, 3, 2]]];
    If[tuples === {}, Throw[None, "quodWorlds"]];
    (* Random numbers meet a false inequality now and then, so eight examples would let one pass by luck. Two sides are never equal by
       luck. An example in which a sum did not settle is not counted among those that are tried. *)
    wanted = If[Length[sides] == 1, 40, 8];
    runAll[] := Do[If[AbsoluteTime[] > stopAt || bad =!= None || agree >= wanted || round - unsettled > 22 + wanted, Break[]];
      size = tuples[[Mod[round - 1, Length[tuples]] + 1]];
      Do[value[keyOf[sizes[[j]]]] = size[[j]], {j, Length[sizes]}];
      drawn = Do[
        Do[Module[{good = styles[i, size]}, 
            (* Where sums did not settle, smaller numbers are tried. *)
            If[unsettled >= 2 && IntersectingQ[good, {"small", "rows", "columns", "part", "minus"}], good = Intersection[good, {"small", "rows", "columns", "part", "minus"}]];
            (* Both signs of every number, in all combinations of three, and not only where chance has it: Sqrt[g^2] is not g. *)
            If[objects[[i, 2]] === "scalar" && try <= 6, good = With[{below = Intersection[good, {"negative", "minus"}]}, If[below =!= {} && BitAnd[BitShiftRight[agree, Mod[i, 3]], 1] == 1, below, Replace[Complement[good, below], {} -> good]]]];
            style = If[round <= Length[tuples] && try <= 4, First[good], RandomChoice[good]]];
          Do[value[i] = draw[i, style]; If[allTrue[about[i]], Break[]], {12}], {i, Length[objects] - Length[sizes]}];
        (* Two places may be the same one. *)
        If[try <= 6 && Mod[round, 4] >= 2, With[{all = Select[Range[Length[objects]], MemberQ[places, objects[[#, 1]]] &]}, Do[value[i] = value[First[all]], {i, all}]]];
        order = If[try <= 2, joint, RandomSample[joint]];
        If[satisfy[] && (! plainly || AllTrue[unsaid, objects[[#, 2]] =!= "scalar" || TrueQ[value[#] > 0] &]), Return[True, Do]], {try, 12}];
      If[drawn =!= True, Continue[]];
      got = Catch[TimeConstrained[evaluate /@ sides, Max[0.1, Min[5, stopAt - AbsoluteTime[]]], "late"], "quodWorldsOne"];
      If[got === "late", Break[]];
      If[got === "unsettled", unsettled++; Continue[]];
      unread = Select[facts, truth[evaluate[#[[2]]]] === None &][[All, 1]];
      If[Length[sides] == 1,
        got = truth[First[got]];
        Which[got === True, agree++; AppendTo[used, size], got === False, bad = {True, False}, True, Throw[None, "quodWorlds"]],
        {l, r} = plainOf /@ got;
        (* A greatest value that is infinite, or missing, in one of the examples is no agreement. *)
        If[! numbers[l] || ! numbers[r], If[peaks, Throw[None, "quodWorlds"], Continue[]]];
        If[! ListQ[l] && l == 0, l = 0 r]; If[! ListQ[r] && r == 0, r = 0 l];
        Which[
          Dimensions[l] === Dimensions[r] && near[l, r], agree++; AppendTo[used, size],
          slopes && MatrixQ[l] && MatrixQ[r] && Dimensions[l] === Reverse[Dimensions[r]] && near[l, Transpose[r]], layout = True,
          Dimensions[l] =!= Dimensions[r], Throw[None, "quodWorlds"],
          True, bad = {l, r}]],
      {round, 150}];
    runAll[];
    (* A paper that says nothing of a number or a matrix may mean a positive or a real one, so a difference has to show for those too. *)
    unsaid = Select[Range[Length[objects] - Length[sizes]], If[objects[[#, 2]] === "scalar", about[#] === {}, MemberQ[fields, objects[[#, 1]]] && objects[[#, 4]] =!= Reals] &];
    If[bad =!= None && unsaid =!= {},
      plainly = True; bad = None; agree = 0; unsettled = 0; used = {};
      Do[If[objects[[i, 2]] =!= "scalar", objects[[i, 4]] = Reals], {i, unsaid}];
      runAll[]; If[bad === None, Throw[None, "quodWorlds"]]];
    Which[
      bad =!= None, <|"guessed" -> guessed, "differs" -> {Table[If[objects[[i, 1]] === extent, Nothing, objects[[i, 1]] -> value[i]], {i, Join[Range[Length[objects] - Length[sizes] + 1, Length[objects]], Range[Length[objects] - Length[sizes]]]}], First[bad], Last[bad]}, "unread" -> unread, "claim" -> Length[sides] == 1, "heads" -> heads|>,
      layout, <|"layout" -> True|>,
      agree >= If[Length[sides] == 1, 20, 5], <|"agrees" -> agree, "sizes" -> Function[t, DeleteCases[Thread[sizes -> t], extent -> _]] /@ DeleteDuplicates[used], "unsettled" -> unsettled, "guessed" -> guessed|>,
      True, None], "quodWorlds"]];

(* Averages of averages, as in E[E[X | Y]] == E[X], and of a sample x[1], ..., x[n], over a few outcomes with random chances. E[X | Y] is
   the average over the outcomes that share the value of Y, so Y takes fewer values than X. A sample is drawn from one distribution,
   each member apart from the others, for the first few n. "avg" is the head of an average, "random" what the context calls random.
   Gives <|"differs" -> {left, right}, "sample" -> names, "unread" -> facts|>, <|"agrees" -> tests, "sample" -> names, "sizes" -> sizes|>, or None. *)
quodOutcomes[sidesIn_Hold, factsIn_List, randomIn_List, avg_, seconds_] := Module[
  {value, symHead, dummy, letters, facts, coarse, plain, sample, sizes, others, apart, groups, single, outcomes, at, mean, given, run, holds, agree = 0, bad = None, used = {}, size, positive, whole, number, signs, l, r, unread = {}, stopAt = AbsoluteTime[] + seconds,
   round, name, weights, levels, values, kept, a, b, c, d, e, f, h, i, j, k, n, o, q, s, t, u, v, w, x, y, z},
  symHead = Head[Unevaluated[dummy]];
  letters[z_] := DeleteDuplicates@Cases[z, s_ /; Head[Unevaluated[s]] === symHead && ! NumericQ[s] && ! NameQ["System`" <> ToString[Unevaluated[s]]], {0, Infinity}, Heads -> True];
  facts = factsIn //. {u___, Hold[And[x_, y__]], v___} :> {u, Hold[x], Hold[And[y]], v} //. Hold[And[x_]] :> Hold[x];
  Catch[
    If[! FreeQ[sidesIn, Integrate | Limit | D | Derivative | Dot | Tr | Det | Transpose | ConjugateTranspose | Distributed | Series | Infinity | Independent | RandomQuantity], Throw[None, "quodOutcomes"]];
    (* The random names: x where x[i] is meant, X itself otherwise. *)
    sample = Select[randomIn, Function[x, ! FreeQ[sidesIn, HoldPattern[x[_]]]]];
    coarse = Intersection[randomIn, letters[Cases[sidesIn, HoldPattern[Conditioned[_, b_]] :> Hold[b], {0, Infinity}]]];
    plain = Select[Complement[randomIn, sample], ! FreeQ[sidesIn, #] &];
    If[sample === {} && coarse === {} || ! AllTrue[randomIn, Head[#] === symHead &], Throw[None, "quodOutcomes"]];
    If[sample =!= {} && (Length[sample] > 1 || plain =!= {} || coarse =!= {}), Throw[None, "quodOutcomes"]];
    a = DeleteDuplicates[Join @@ Cases[sidesIn, (Sum | Product)[_, ranges__] :> Cases[Hold[ranges], {v_, __} :> v, {1}], {0, Infinity}]];
    sizes = Complement[letters[Cases[sidesIn, (Sum | Product)[_, ranges__] :> Cases[Hold[ranges], {_, more__} :> Hold[more], {1}], {0, Infinity}]], a];
    If[Length[sizes] > 1 || sample =!= {} && sizes === {}, Throw[None, "quodOutcomes"]];
    others = Complement[letters[sidesIn], a, sizes, randomIn, letters[{avg}]];
    facts = Select[facts, IntersectingQ[letters[#], Join[randomIn, others]] && FreeQ[#, RandomQuantity] && ! MatchQ[#, Hold[Element[_, _]]] &];
    apart = Cases[facts, Hold[Independent[x__]] :> {x}];
    If[sample === {} && ! FreeQ[apart, Alternatives @@ Join[plain, coarse]] && ! AllTrue[apart, AllTrue[#, MemberQ[randomIn, #] &] &], Throw[None, "quodOutcomes"]];
    facts = DeleteCases[facts, Hold[_Independent]];
    positive = letters[Cases[factsIn, Hold[Greater[x_, 0]] | Hold[GreaterEqual[x_, 0]] | Hold[Less[0, x_]] | Hold[LessEqual[0, x_]] :> Hold[x]]];
    whole = letters[Cases[factsIn, Hold[Element[x_, Integers]] :> Hold[x]]];
    number[x_] := Which[MemberQ[whole, x], RandomInteger[{1, 9}], MemberQ[positive, x], RandomInteger[{1, 60}]/10, True, RandomChoice[{1, -1}] RandomInteger[{1, 60}]/10];
    (* An outcome is {chance, rules for the random names}. Quantities stated to be independent have outcomes of their own. *)
    levels[names_, many_] := With[{q = RandomInteger[{1, 9}, many]}, Table[{q[[i]]/Total[q], {}}, {i, many}]];
    single[names_] := Module[{outer, inner},
      outer = levels[names, 3]; outer = Function[one, {First[one], (# -> number[#]) & /@ Intersection[names, coarse]}] /@ outer;
      inner = Complement[names, coarse];
      If[inner === {}, Return[outer, Module]];
      Join @@ (Function[one, Function[two, {First[one] First[two], Join[Last[one], (# -> number[#]) & /@ inner]}] /@ levels[inner, 2]] /@ outer)];
    outcomes[k_] := Which[
      sample =!= {}, With[{x = First[sample], one = Table[{c, number[First[sample]]}, {c, With[{q = RandomInteger[{1, 9}, 3]}, q/Total[q]]}]},
        Function[set, {Times @@ set[[All, 1]], With[{drawn = set[[All, 2]]}, {x -> Function[j, If[IntegerQ[j] && 1 <= j <= Length[drawn], drawn[[j]], None]]}]}] /@ Tuples[one, k]],
      True, groups = With[{all = Union[plain, coarse]}, With[{sets = Select[Intersection[#, all] & /@ apart, Length[#] > 1 &]},
          If[sets === {}, {all}, Join[List /@ First[sets], With[{rest = Complement[all, First[sets]]}, If[rest === {}, {}, Throw[None, "quodOutcomes"]]]]]]];
        If[Length[groups] > 3, Throw[None, "quodOutcomes"]];
        Function[set, {Times @@ set[[All, 1]], Join @@ set[[All, 2]]}] /@ Tuples[single /@ groups]];
    (* The value of an expression in one outcome. *)
    at[e_, o_, all_] := e //. {HoldPattern[avg[Conditioned[x_, y_]]] :> With[{v = given[Hold[x], Hold[y], o, all]}, v /; True], HoldPattern[avg[x_]] :> With[{v = mean[Hold[x], all]}, v /; True]} /. Last[o];
    mean[h_Hold, all_] := Total[(First[#] value[at[h, #, all]]) & /@ all];
    given[h_Hold, y_Hold, o_, all_] := With[{here = value[y /. Last[o]]}, kept = Select[all, value[y /. Last[#]] === here &]; mean[h, all, kept]];
    mean[h_Hold, all_, some_] := Total[(First[#] value[at[h, #, all]]) & /@ some]/Total[First /@ some];
    value[h_Hold] := With[{v = ReleaseHold[h]}, If[NumericQ[v] || MatchQ[v, True | False], v, Throw[None, "quodOutcomes"]]];
    Do[If[bad =!= None || AbsoluteTime[] > stopAt, Break[]];
      size = If[sizes === {}, 1, Mod[round, 2] + 2];
      With[{all = outcomes[size], put = Join[(# -> size) & /@ sizes, (# -> number[#]) & /@ others]},
        holds = Quiet[Table[Catch[value[at[Extract[f, {1}, Hold] /. put, {1, {}}, all]], "quodOutcomes"], {f, facts}]];
        If[MemberQ[holds, False], Continue[]];
        unread = Pick[facts, holds, None];
        {l, r} = Table[value[at[Extract[sidesIn, {i}, Hold] /. put, {1, {}}, all]], {i, 2}];
        If[TrueQ[Simplify[l == r]] || Abs[N[l - r, 30]] <= 10^-20, agree++; used = Union[used, {size}], bad = {l, r}]],
      {round, 12}];
    Which[
      bad =!= None, <|"differs" -> bad, "sample" -> sample, "unread" -> unread|>,
      agree >= 6, <|"agrees" -> agree, "sample" -> sample, "sizes" -> If[sizes === {}, {}, {First[sizes] -> #} & /@ used], "apart" -> apart|>,
      True, None], "quodOutcomes"]];

(* Values from every part of what the conditions allow. A condition with several cases, such as |x| == |y|, x^2 == 4 or p || q, holds
   in parts that random values with their signs turned may never reach, and agreement in one part says nothing of the others. Reduce
   takes the conditions apart, and values are drawn in each part, with either sign of the quantities in "own" wherever the part has it.
   Quantities in "loose" may be complex: for them there are values off the real line too, where the conditions allow any.
   "farValues" are large sizes to try too, and "few" asks for one point a part.
   Gives <|"points" -> real values, "far" -> large ones, "turned" -> complex values, "all" -> whether each part was reached or shown to be empty|>, or None
   where no condition on the quantities in "own" has cases, so that random values will do. *)
quodParts[condsIn_List, vars_List, own_List, ints_List, loose_List, farValues_List, few_, seconds_] := Module[
  {names, back, real, conds, opaque, relations, gapsOf, cased, split, namesIn, linked, groups, rest, truth, size, sides, pick, seek, reduced,
   cellsOf, reach, phases, stopAt = AbsoluteTime[] + seconds, all = True, perGroup, points, turned, others, whole, meets, far, big = False, remote = {},
   k, one0, cell, want, v, i, tryNumber, whole0, point0},
  names = Table[Module[{v}, v], {Length[vars]}];
  back = Thread[names -> vars];
  real[e_] := e //. {Re[x_ /; FreeQ[x, Complex]] :> x, Conjugate[x_ /; FreeQ[x, Complex]] :> x, Im[x_ /; FreeQ[x, Complex]] :> 0,
    r_Real :> With[{q = Rationalize[r, 0]}, q /; True],
    HoldPattern[Element[x_, PositiveReals | PositiveIntegers | PositiveRationals]] :> x > 0, HoldPattern[Element[x_, NegativeReals | NegativeIntegers | NegativeRationals]] :> x < 0,
    HoldPattern[Element[x_, NonNegativeReals | NonNegativeIntegers | NonNegativeRationals]] :> x >= 0, HoldPattern[Element[x_, NonPositiveReals | NonPositiveIntegers | NonPositiveRationals]] :> x <= 0};
  relations = Equal | Unequal | Less | LessEqual | Greater | GreaterEqual | Inequality;
  conds = Flatten[If[Head[#] === And, List @@ #, {#}] & /@ (condsIn /. Thread[vars -> names])];
  whole = conds = DeleteCases[conds, True | HoldPattern[Element[_, Reals | Complexes]]];
  conds = DeleteCases[Flatten[If[Head[#] === And, List @@ #, {#}] & /@ real[conds]], True | HoldPattern[Element[_, Integers | Rationals | Algebraics]]];
  namesIn[e_] := Select[names, ! FreeQ[e, #] &];
  (* What Reduce can't take apart: a remainder, a function known only by name. *)
  opaque[c_] := ! MatchQ[Head[c], relations] || ! FreeQ[c, h_[___] /; ! MemberQ[{Plus, Times, Power, Abs, Sign, Max, Min, List, Log, Exp, Sin, Cos, Tan, Sinh, Cosh, Tanh,
    ArcSin, ArcCos, ArcTan, Equal, Unequal, Less, LessEqual, Greater, GreaterEqual, Inequality, Rational}, h]];
  gapsOf[c_] := Subtract @@@ Partition[If[Head[c] === Inequality, List @@ c[[1 ;; ;; 2]], List @@ c], 2, 1];
  (* A linear condition leaves one piece, and so does one that only leaves something out. *)
  cased[c_] := Which[
    MatchQ[Head[c], Or | Not | Xor | Implies | Nor | Nand | Equivalent], True,
    Head[c] === And, AnyTrue[List @@ c, cased],
    Head[c] === Unequal || ! MatchQ[Head[c], relations], False,
    opaque[c], ! FreeQ[c, Abs | Sign | Max | Min] && Head[c] === Equal,
    True, With[{v = namesIn[c]}, AnyTrue[gapsOf[c], ! PolynomialQ[#, v] || Max[0, Total /@ First /@ CoefficientRules[#, v]] > 1 &]]];
  linked[start_, given_] := FixedPoint[Function[known, Union[known, Flatten[Select[namesIn /@ given, IntersectingQ[#, known] &]]]], start];
  split[c_] := Which[Head[c] === Or, Join @@ (split /@ List @@ c), Head[c] === And, Module[{parts = split /@ List @@ c},
      If[Times @@ Length /@ parts > 200, Throw[None, "quodParts"]]; Join @@@ Tuples[parts]], c === True, {{}}, c === False, {}, True, {{c}}];
  (* Whether a condition is seen to hold at a point, to many digits. *)
  truth[c_, at_] := Which[c === True, True, c === False, False,
    Head[c] === And, AllTrue[List @@ c, truth[#, at] &], Head[c] === Or, AnyTrue[List @@ c, truth[#, at] &],
    Head[c] === Equal && FreeQ[c, _List], With[{v = Quiet[N[(List @@ c) /. at, 40]]}, AllTrue[v, NumericQ] && TrueQ[Max[Abs[v - First[v]]] <= 10^-20 (1 + Max[Abs[v]])]],
    True, TrueQ[Quiet[c /. at]] || FreeQ[c, Element] && TrueQ[Quiet[N[c /. at, 30]]]];
  size[] := If[big, RandomChoice[farValues], RandomReal[RandomChoice[{2, 1, 1} -> {{0.35, 4.65}, {0.02, 0.98}, {4., 20.}}]]];
  (* What a comparison says of one name: {operator, bound}. *)
  sides[c_, v_] := Module[{terms = List @@ c, pairs, turn = <|Less -> Greater, Greater -> Less, LessEqual -> GreaterEqual, GreaterEqual -> LessEqual|>},
    pairs = If[Head[c] === Inequality, Table[{terms[[i + 1]], terms[[i]], terms[[i + 2]]}, {i, 1, Length[terms] - 2, 2}], {Head[c], #1, #2} & @@@ Partition[terms, 2, 1]];
    Flatten[Function[p, Which[p[[2]] === v && FreeQ[p[[3]], v], {{p[[1]], p[[3]]}}, p[[3]] === v && FreeQ[p[[2]], v], {{Lookup[turn, p[[1]], p[[1]]], p[[2]]}}, True, {}]] /@ pairs, 1]];
  (* One point of a part, name by name, as Reduce orders them. "want" gives signs. *)
  pick[cell_, order_, want_, given_] := Module[{at = {}, mine, equal, lo, hi, value, bounds, left = cell, sign},
    Do[
      mine = Select[left, ! FreeQ[#, v] && MatchQ[Head[#], relations] &];
      bounds = Select[Join @@ (sides[#, v] & /@ mine), FreeQ[Last[#], Alternatives @@ Append[Select[names, FreeQ[at, # -> _] &], _C]] &];
      sign = Lookup[want, v, 0];
      equal = SelectFirst[bounds, First[#] === Equal &, None];
      value = If[equal =!= None, Last[equal],
        lo = Max[If[sign > 0, 0, -Infinity], N[Last[#], 30] & /@ Select[bounds, MemberQ[{Greater, GreaterEqual}, First[#]] &]];
        hi = Min[If[sign < 0, 0, Infinity], N[Last[#], 30] & /@ Select[bounds, MemberQ[{Less, LessEqual}, First[#]] &]];
        If[! MatchQ[{lo, hi}, {_?NumericQ | -Infinity, _?NumericQ | Infinity}] || ! TrueQ[lo <= hi], Return[None, Module]];
        Which[
          Head[v] === C || MemberQ[ints, v /. back],
            {lo, hi} = {If[lo === -Infinity, If[hi === Infinity, If[Head[v] === C, -2, -7], Floor[hi] - 6], Ceiling[lo]], If[hi === Infinity, If[lo === -Infinity, If[Head[v] === C, 2, 7], Ceiling[lo] + 6], Floor[hi]]};
            If[lo > hi, Return[None, Module]]; RandomInteger[{lo, hi}],
          lo === -Infinity && hi === Infinity, RandomChoice[{-1, 1}] Rationalize[size[], 1/100],
          hi === Infinity, With[{s = size[]}, Rationalize[lo + s, s/100]],
          lo === -Infinity, With[{s = size[]}, Rationalize[hi - s, s/100]],
          True, Rationalize[lo + (hi - lo) RandomReal[{1/25, 24/25}], (hi - lo)/100]]];
      If[! TrueQ[Quiet[Element[N[value, 30], Reals]]] || ! FreeQ[value, Alternatives @@ names] || sign != 0 && ! TrueQ[N[sign value, 30] > 0], Return[None, Module]];
      AppendTo[at, v -> value];
      left = Quiet[left /. v -> value];
      If[MemberQ[left, False], Return[None, Module]],
      {v, Join[DeleteDuplicates@Cases[cell, _C, {0, Infinity}], order]}];
    at = DeleteCases[at, _C -> _];
    If[AllTrue[given, truth[#, at] &] && AllTrue[order, ! MemberQ[ints, # /. back] || IntegerQ[RootReduce[# /. at]] &], at, None]];
  (* Up to two points of a part with these signs, {} where it is seen to have none, or None where that can't be told. *)
  seek[cell_, order_, want_, given_] := Module[{found = {}, at, some, params, asked},
    Do[If[Length[found] < If[few, 1, 2] && AbsoluteTime[] < stopAt, at = Quiet[pick[cell, order, want, given]]; If[at =!= None && ! MemberQ[found, at], AppendTo[found, at]]],
      {tryNumber, If[AnyTrue[given, opaque], 60, 10]}];
    If[found =!= {},
      If[! few, big = True; at = Quiet[pick[cell, order, want, given]]; big = False; If[at =!= None && ! MemberQ[found, at], AppendTo[remote, at]]];
      Return[found, Module]];
    params = DeleteDuplicates@Cases[cell, _C, {0, Infinity}];
    asked = Join[cell, KeyValueMap[If[#2 > 0, #1 > 0, #1 < 0] &, want], Element[#, Integers] & /@ Select[order, MemberQ[ints, # /. back] &]];
    some = Quiet@TimeConstrained[FindInstance[And @@ asked, Join[params, order], Reals], Max[0.05, Min[1, stopAt - AbsoluteTime[]]], None];
    Which[some === {}, {}, MatchQ[some, {{__Rule}}] && AllTrue[given, truth[#, First[some]] &], {DeleteCases[First[some], _C -> _]}, True, None]];
  (* The parts of one group of conditions, or None. *)
  cellsOf[given_, order_] := Module[{cases = Join @@@ Tuples[split[If[MatchQ[Head[#], relations], #, LogicalExpand[#]]] & /@ given], clean, red},
    If[Length[cases] > 24, Return[None, Module]];
    red = Function[one, clean = Select[one, ! opaque[#] &];
      If[clean === {}, {{}}, With[{r = Quiet@TimeConstrained[Reduce[And @@ clean, order, Reals], Max[0.05, Min[3, stopAt - AbsoluteTime[]]], $Aborted]},
        If[r === $Aborted || ! FreeQ[r, Reduce | Exists | ForAll | Root[_, _, ___][_]], None, split[r]]]]] /@ cases;
    If[MemberQ[red, None], None, DeleteDuplicates[Join @@ red]]];
  (* Either sign of each of the step's own quantities, all of them together where they are few. *)
  reach[given_, order_, mine_] := Module[{cells, free, wants, found, got = {}, some},
    remote = {};
    cells = cellsOf[given, order];
    If[cells === None || Length[cells] > 60, Return[None, Module]];
    (* All parts once before the signs, so that none is left out when the time ends. *)
    Do[
      If[AbsoluteTime[] > stopAt, Return[None, Module]];
      some = False;
      free = Select[mine, Function[v, ! AnyTrue[cell, MatchQ[#, v == _?NumericQ | _?NumericQ == v] &]]];
      wants = Which[free === {}, {}, Length[free] <= 4, Tuples[{1, -1}, Length[free]],
        True, DeleteDuplicates@Join[{ConstantArray[1, Length[free]], ConstantArray[-1, Length[free]]}, 1 - 2 IdentityMatrix[Length[free]], RandomChoice[{1, -1}, {8, Length[free]}]]];
      Do[
        found = seek[cell, order, AssociationThread[free -> want], given];
        If[found === None, all = False, If[found =!= {}, some = True; got = Join[got, found]]],
        {want, wants}];
      If[! some, found = seek[cell, order, <||>, given]; If[found === None, all = False, got = Join[got, found]]],
      {cell, cells}];
    {DeleteDuplicates[got], cells, remote}];
  (* Complex values: a real point turned by phases, or the equations of a part at complex values of the rest. *)
  phases[found_, cells_, order_, given_] := Module[{free = Select[order, MemberQ[loose, # /. back] &], got = {}, at, equal, turn, tries = 0},
    If[free === {}, Return[{}, Module]];
    turn[] := Exp[I Rationalize[RandomReal[{-3, 3}], 1/100]];
    Do[With[{one = turn[]},
        at = one0 /. (v_ -> x_) :> (v -> If[MemberQ[free, v], x one, x]); If[AllTrue[given, truth[#, at] &], AppendTo[got, at]];
        at = one0 /. (v_ -> x_) :> (v -> If[MemberQ[free, v], x turn[], x]); If[AllTrue[given, truth[#, at] &], AppendTo[got, at]]],
      {one0, If[Length[found] > 12, RandomSample[found, 12], found]}];
    Do[
      equal = Cases[cell, HoldPattern[Equal[v_, e_]] /; MemberQ[free, v] && FreeQ[e, v] :> (v -> e)];
      If[AbsoluteTime[] < stopAt && FreeQ[cell, C] && DuplicateFreeQ[equal[[All, 1]]],
        Do[at = (# -> If[MemberQ[free, #], Rationalize[size[], 1/100] turn[], # /. RandomChoice[found]]) & /@ Complement[order, equal[[All, 1]]];
          at = Join[at, (First[#] -> (Last[#] //. Join[equal, at])) & /@ equal];
          If[AllTrue[given, truth[#, at] &], AppendTo[got, at]], {2}]],
      {cell, If[found === {}, {}, cells]}];
    got];
  Catch[
    If[AnyTrue[conds, # === False &], Throw[None, "quodParts"]];
    k = Select[conds, cased];
    groups = own /. Thread[vars -> names];
    If[! IntersectingQ[linked[groups, conds], Flatten[namesIn /@ k]], Throw[None, "quodParts"]];
    (* Conditions that share no quantity are met one by one. *)
    rest = linked[Intersection[linked[groups, conds], Flatten[namesIn /@ k]], conds];
    perGroup = {}; others = names;
    While[others =!= {},
      With[{one = linked[{First[others]}, conds]},
        AppendTo[perGroup, {one, Select[conds, IntersectingQ[namesIn[#], one] &]}]; others = Complement[others, one]]];
    perGroup = Function[g, Module[{order = Join[Intersection[g[[1]], groups], Complement[g[[1]], groups]], mine, got, made},
        mine = If[IntersectingQ[g[[1]], rest], Intersection[g[[1]], groups], {}];
        got = If[g[[2]] === {}, {Table[(# -> If[MemberQ[ints, # /. back], RandomInteger[{1, 7}], Rationalize[size[], 1/100]] RandomChoice[{-1, 1}]) & /@ order, {8}], {{}}, {}}, reach[g[[2]], order, mine]];
        If[got === None || First[got] === {}, all = False; Throw[<|"points" -> {}, "far" -> {}, "turned" -> {}, "all" -> False|>, "quodParts"]];
        made = phases[First[got], got[[2]], order, g[[2]]];
        {First[got], made, got[[3]]}]] /@ perGroup;
    (* Each point of each group at least once, and with others of the other groups. *)
    k = Min[40, Max[Length /@ perGroup[[All, 1]]] If[Count[perGroup, g_ /; Length[First[g]] > 1] > 1, 2, 1]];
    k = Max[k, Max[Length /@ perGroup[[All, 1]]]];
    points = Transpose[Function[g, Module[{list = RandomSample[First[g]]}, Take[Join @@ ConstantArray[list, Ceiling[k/Length[list]]], k]]] /@ perGroup];
    points = Join @@@ points;
    turned = If[AllTrue[perGroup, #[[2]] === {} &], {}, Table[Join @@ (Function[g, RandomChoice[If[g[[2]] === {}, First[g], g[[2]]]]] /@ perGroup), {Min[12, 2 Max[Length /@ perGroup[[All, 2]]]]}]];
    far = Join @@ Table[Join @@ Table[If[i === whole0, point0, RandomChoice[First[perGroup[[i]]]]], {i, Length[perGroup]}], {whole0, Length[perGroup]}, {point0, Take[Last[perGroup[[whole0]]], UpTo[24]]}];
    meets = Function[at, AllTrue[whole, truth[#, at] &]];
    <|"points" -> (Select[points, meets] /. back), "far" -> (Select[far, meets] /. back), "turned" -> (Select[turned, meets] /. back), "all" -> all && AllTrue[points, meets]|>, "quodParts"]];

(* Grad, Div, Curl and Laplacian of fields known only by name. Wolfram needs the components for these, so the vectors, matrices and
   vector fields are written out, with names such as Subscript[f, 1], and where the dimension is a letter the steps are checked with 1,
   2 and 3 in its place. None where there is nothing to write out, or where what is a vector can't be told. *)
quodFields[defsIn_Hold, givenIn_Hold, stepsIn_List, timeShare_] := Module[
  {symHead, dummy, ops = Grad | Div | Curl | Laplacian, userQ, given, defs, own, spaces, dimOf, dim, free, sizes, part, vectors, matrices, build, sub, splice, answers, passing, whole, fits, chosen, base, best, entry, i, j, k},
  If[timeShare === 0 || FreeQ[{defsIn, stepsIn}, ops], Return[None, Module]];
  symHead = Head[Unevaluated[dummy]];
  userQ[h_] := (Head[Unevaluated[h]] === symHead && ! NameQ["System`" <> ToString[Unevaluated[h]]]) || Head[Unevaluated[h]] === Subscript;
  (* f(x) = f says nothing. *)
  defs = DeleteCases[defsIn, Verbatim[RuleDelayed][f_, f_ | Verbatim[Function][_, f_] | Verbatim[Function][{x__}, f_[x__]]], {1}];
  own = Cases[defs, Verbatim[RuleDelayed][name_, _] :> name, {1}];
  given = Flatten[Replace[List @@ (Hold /@ givenIn), HoldPattern[Hold[And[p__]]] :> List @@ (Hold /@ Hold[p]), {1}]];
  spaces = DeleteDuplicates[Cases[{defsIn, givenIn, stepsIn}, (Grad | Div | Curl | Laplacian)[_, v_, ___] :> v, {0, Infinity}] //. (List @@ defs)];
  vectors = Join @@ Cases[given, HoldPattern[Element[lhs_, Vectors[n_, field___]]] :> ({#, n, {field}} & /@ If[MemberQ[{Alternatives, List}, Head[lhs]], List @@ lhs, {lhs}]), {0, Infinity}];
  matrices = Join @@ Cases[given, HoldPattern[Element[lhs_, Matrices[n_, field___]]] :> ({#, n, {field}} & /@ If[MemberQ[{Alternatives, List}, Head[lhs]], List @@ lhs, {lhs}]), {0, Infinity}];
  dimOf[v_] := Which[ListQ[v], If[AllTrue[v, userQ[#] || userQ[Head[#]] &], Length[v], None], MatchQ[v, Array[_?userQ, _]], Last[v],
    userQ[v], SelectFirst[vectors, First[#] === v &, {v, None}][[2]], True, None];
  spaces = DeleteDuplicates[dimOf /@ spaces];
  If[Length[spaces] != 1 || MemberQ[spaces, None], Return[None, Module]];
  dim = First[spaces] //. (List @@ defs);
  free = userQ[dim];
  If[! free && ! MatchQ[dim, 1 | 2 | 3 | 4], Return[None, Module]];
  (* What is said of the dimension alone chooses the sizes, and is then used up. *)
  part[p_Hold, k_] := TrueQ[ReleaseHold[p /. dim -> k]];
  fits[k_] := AllTrue[Select[given, ! FreeQ[#, dim] && FreeQ[#, _Element?(Function[e, ! AtomQ[First[e]]])] && Complement[Cases[#, x_ /; userQ[x], {1, Infinity}], {dim}] === {} &], ReleaseHold[# /. dim -> k] =!= False &];
  sizes = If[free, Select[If[FreeQ[{defs, stepsIn}, Curl], {1, 2, 3}, {3}], fits], {dim}];
  (* A curl needs three dimensions, and an assumption can leave no other size: then these are all there are. *)
  whole = ! free || ! FreeQ[{defs, stepsIn}, Curl] || NoneTrue[Range[4, 12], fits];
  If[sizes === {}, Return[None, Module]];
  sub[Subscript[b_, l__], i__] := Subscript[b, l, i];
  sub[b_, i__] := Subscript[b, i];
  build[k_] := Module[{all, arrays, comps, names, inert, exprs, fields = {}, scalars, need, d, g, c, dot, plain, vectorish, extra = {}, dropped = False, entry, facts, rows, rest},
    comps[x_] := Table[sub[x, i], {i, k}];
    all = {defs, given, stepsIn} /. If[free, dim -> k, {}];
    arrays = DeleteDuplicates@Cases[all, HoldPattern[Array[x_, _]] :> x, {0, Infinity}];
    all = all /. Flatten[Function[x, With[{list = comps[x], run = splice @@ comps[x]}, {HoldPattern[Sequence @@ Array[x, _]] -> run, HoldPattern[Array[x, _]] -> list}]] /@ arrays];
    all = all //. Join[{h_[a___, splice[l__], b___] :> h[a, l, b]}, Flatten[Function[x, Table[With[{y = sub[x, i], j = i}, HoldPattern[x[j]] -> y], {i, k}]] /@ arrays]];
    (* Named vectors and matrices become their components. *)
    facts[x_] := Cases[givenIn, (h : DiagonalMatrixQ | SymmetricMatrixQ | AntisymmetricMatrixQ | HermitianMatrixQ | PositiveDefiniteMatrixQ | PositiveSemidefiniteMatrixQ | OrthogonalMatrixQ | InvertibleMatrixQ)[x] :> h, {0, Infinity}];
    names = {};
    Do[If[userQ[entry[[1]]] && ! MemberQ[own, entry[[1]]] && (entry[[2]] /. dim -> k) === k,
        AppendTo[names, entry[[1]] -> comps[entry[[1]]]];
        If[MemberQ[entry[[3]], Reals], extra = Join[extra, With[{y = #}, Hold[Element[y, Reals]]] & /@ comps[entry[[1]]]]]], {entry, vectors}];
    Do[If[userQ[entry[[1]]] && ! MemberQ[own, entry[[1]]],
        If[(entry[[2]] /. dim -> k) =!= {k, k}, Return[None, Module]];
        rows = Table[sub[entry[[1]], i, j], {i, k}, {j, k}];
        rest = facts[entry[[1]]];
        If[MemberQ[rest, DiagonalMatrixQ], rows = rows IdentityMatrix[k]];
        If[MemberQ[rest, SymmetricMatrixQ] || MemberQ[rest, HermitianMatrixQ] && MemberQ[entry[[3]], Reals], rows = Table[rows[[Min[i, j], Max[i, j]]], {i, k}, {j, k}]];
        If[MemberQ[rest, AntisymmetricMatrixQ], rows = Table[Sign[j - i] rows[[Min[i, j], Max[i, j]]], {i, k}, {j, k}]];
        (* What the components can't be made to show is left out, and then nothing found to differ may count. *)
        If[Complement[rest, {DiagonalMatrixQ, SymmetricMatrixQ, AntisymmetricMatrixQ, If[MemberQ[entry[[3]], Reals], HermitianMatrixQ, DiagonalMatrixQ]}] =!= {}, dropped = True];
        AppendTo[names, entry[[1]] -> rows];
        If[MemberQ[entry[[3]], Reals], extra = Join[extra, With[{y = #}, Hold[Element[y, Reals]]] & /@ DeleteDuplicates@Cases[rows, _Subscript, {2}]]]], {entry, matrices}];
    all[[2]] = Select[all[[2]], Function[p, FreeQ[p, HoldPattern[Element[_, _Matrices | _Vectors]]] && FreeQ[p, DiagonalMatrixQ | SymmetricMatrixQ | AntisymmetricMatrixQ | HermitianMatrixQ | PositiveDefiniteMatrixQ | PositiveSemidefiniteMatrixQ | OrthogonalMatrixQ | InvertibleMatrixQ] &&
      (* A class of functions, as in "p is smooth", is taken for granted. *)
      FreeQ[p, HoldPattern[Element[_, h_[___]]] /; ! MemberQ[{Alternatives, Interval}, h]] && ! part[p, k]]];
    all = all /. (h_Subscript :> h) /. names;
    (* A field of the point is a function of its coordinates. *)
    all = all //. h_[a___, List[l__], b___] /; userQ[h] && ! MemberQ[own, h] && FreeQ[Hold[l], List] :> h[a, l, b];
    (* Which fields are vectors: those declared so, and those that stand where only a vector can. *)
    fields = DeleteDuplicates@Cases[vectors[[All, 1]], x_ /; ! AtomQ[x] && userQ[Head[x]] :> Head[x]];
    exprs = Flatten[{List @@ (Flatten[Hold @@ all[[2]]] /. HoldPattern[Hold[x_]] :> x), all[[3]]} /. {Grad -> g, Div -> d, Curl -> c, Dot -> dot}];
    exprs = Quiet[ReleaseHold[exprs //. (List @@ (all[[1]] /. {Grad -> g, Div -> d, Curl -> c, Dot -> dot}))]];
    plain[e_] := MatchQ[e, _[___]] && userQ[Head[e]] && Head[e] =!= Subscript;
    scalars = DeleteDuplicates@Join[
      Cases[exprs, (g | Laplacian)[f_?plain, _] :> Head[f], {0, Infinity}],
      Cases[exprs, (Log | Exp | Sqrt | Less | Greater | LessEqual | GreaterEqual)[___, f_?plain, ___] :> Head[f], {0, Infinity}],
      Cases[exprs, Power[E, x_] :> Cases[{x}, f_?plain :> Head[f], {1, 3}], {0, Infinity}] // Flatten];
    scalars = Complement[scalars, fields];
    vectorish[e_] := ListQ[e] || MemberQ[{g, c}, Head[e]] || plain[e] && MemberQ[fields, Head[e]] || MemberQ[{Plus, Times}, Head[e]] && AnyTrue[List @@ e, vectorish] ||
      Head[e] === dot && MatrixQ[First[e]] && ! MatrixQ[Last[e]];
    need[e_] := Which[
      plain[e], If[! MemberQ[scalars, Head[e]], AppendTo[fields, Head[e]]],
      Head[e] === Plus, Scan[need, List @@ e],
      Head[e] === Times, If[! AnyTrue[List @@ e, vectorish],
        With[{open = Select[List @@ e, plain[#] && ! MemberQ[scalars, Head[#]] &]}, If[Length[open] == 1, need[First[open]]]]]];
    Do[Scan[need, Cases[exprs, (d | c)[e_, _] :> e, {0, Infinity}]];
      Scan[need, Flatten[Cases[exprs, dot[e__] :> Select[{e}, ! MatrixQ[#] &], {0, Infinity}], 1]], {2}];
    fields = DeleteDuplicates[Complement[fields, own]];
    all = all /. Flatten[Function[f, With[{hs = comps[f]}, Switch[k,
      1, With[{h1 = hs[[1]]}, f[a___] :> {h1[a]}],
      2, With[{h1 = hs[[1]], h2 = hs[[2]]}, f[a___] :> {h1[a], h2[a]}],
      3, With[{h1 = hs[[1]], h2 = hs[[2]], h3 = hs[[3]]}, f[a___] :> {h1[a], h2[a], h3[a]}],
      _, With[{h1 = hs[[1]], h2 = hs[[2]], h3 = hs[[3]], h4 = hs[[4]]}, f[a___] :> {h1[a], h2[a], h3[a], h4[a]}]]]] /@ fields];
    If[! FreeQ[all, Array | splice], None, {all[[1]], Join[Hold[], Sequence @@ all[[2]], Sequence @@ extra], all[[3]], dropped}]];
  answers = Table[With[{made = build[k]}, If[made === None, None,
      If[! free && made[[1]] === defsIn && made[[3]] === stepsIn, None,
        {k, made[[4]], quodCheck[made[[1]], made[[2]], made[[3]], timeShare/Length[sizes], False]}]]], {k, sizes}];
  If[MemberQ[answers, None] || ! AllTrue[answers[[All, 3]], ListQ], Return[None, Module]];
  (* Where a condition such as "positive definite" has no form in components, whole matrices that have it can still be drawn. *)
  base = quodCheck[defsIn, givenIn, stepsIn, If[AnyTrue[answers, #[[2]] &], 15, 0], False];
  passing = {"VERIFIED", "BY_DEFINITION", "BY_ASSUMPTION", "NUMERIC_OK", "SAME_TEXT"};
  chosen = Table[
    best = SelectFirst[answers, ! MemberQ[passing, #[[3, i]]["tag"]] && MemberQ[{"COUNTEREXAMPLE", "FALSE", "FAILS_AT", "SHAPES"}, #[[3, i]]["tag"]] &, None];
    If[best === None, best = SelectFirst[answers, #[[3, i]]["tag"] === "NOT_FOR_ALL" &, None]];
    If[best === None, best = SelectFirst[answers, ! MemberQ[passing, #[[3, i]]["tag"]] &, None]];
    If[best =!= None && best[[2]] && MemberQ[{"COUNTEREXAMPLE", "FALSE", "FAILS_AT", "CONDITIONAL", "NOT_FOR_ALL"}, best[[3, i]]["tag"]], best[[3, i, Key["tag"]]] = "INCONCLUSIVE"];
    If[best === None, best = SelectFirst[Reverse[answers], #[[3, i]]["tag"] === "NUMERIC_OK" &, Last[answers]]];
    If[best[[2]] && best[[3, i]]["tag"] === "INCONCLUSIVE" && KeyExistsQ[base[[i]], "byExample"], base[[i]],
    Join[best[[3, i]], KeyTake[base[[i]], {"readLeft", "readRight", "givenTeX", "defsTeX", "assumTeX"}],
      <|"dimension" -> If[whole, 0, best[[1]]], "dimensionTeX" -> ToString[TeXForm[dim]],
        "dimensions" -> If[! whole && AllTrue[answers, MemberQ[passing, #[[3, i]]["tag"]] &], sizes, {}]|>]],
    {i, Length[stepsIn]}];
  FromCharacterCode[ToCharacterCode[ExportString[chosen, "RawJSON", "Compact" -> True]], "UTF-8"]];

(* Whether a premise stands apart from a claim: there are values at which the definitions and facts hold, the claim is true and the
   premise is not. A premise that follows from the claim is the claim in another form, or part of it, and would prove it by assuming it.
   True only when such values are found. Each unknown function may be taken to be a constant, which is one function it could be, if
   the claim then holds whatever the other values are.
   Matrices, integrals and the like are not searched, so a premise about them never stands apart.
   Values count only where every part of the claim, the premise and the facts is real and finite: a side with no value, or a complex
   one, is not a false side. A premise that takes a root or an inverse function of the quantities never stands apart, since it may
   differ from the claim in nothing but which branch is taken. *)
quodApart[defs_Hold, facts_Hold, claim_Hold, premise_Hold] := Module[
  {rules, put, held, functions, variants, symHead, dummy, named, branched, parts, k},
  symHead = Head[Unevaluated[dummy]];
  (* A name of the paper's, not one of Wolfram's. *)
  named[s_] := Head[s] === symHead && ! NameQ["System`" <> ToString[s]];
  rules = Join[List @@ quodIndexed[defs, {facts, claim, premise}], Cases[facts, HoldPattern[Equal[s_, v_]] /; Head[Unevaluated[s]] === symHead && FreeQ[Hold[v], s] :> (s :> v), {1}]];
  put[h_Hold] := Nest[# /. rules &, h, Length[rules]] /. r_Real :> With[{q = Rationalize[r, 0]}, q /; True];
  held = {put[claim], put[premise], put[facts]};
  If[rules =!= {} && ! FreeQ[held, Alternatives @@ rules[[All, 1]]], Return[False, Module]];
  functions = DeleteDuplicates@Cases[held,
    h_[___] | Derivative[___][h_] /; named[h] :> h, {0, Infinity}, Heads -> True];
  (* What has more than one value, of which the function gives one. *)
  branched[x_] :=
    ! FreeQ[x, (Sqrt | Surd)[u_, ___] /; ! FreeQ[Unevaluated[u], s_ /; named[s]]] ||
    ! FreeQ[x, Power[u_, _Rational | Times[_, Power[_Integer, -1]] | Power[_Integer, -1]] /; ! FreeQ[Unevaluated[u], s_ /; named[s]]] ||
    ! FreeQ[x, (ArcSin | ArcCos | ArcTan | ArcCot | ArcSec | ArcCsc | ArcCosh | ArcSech | ProductLog | Arg)[u___] /; ! FreeQ[Unevaluated[{u}], s_ /; named[s]]];
  (* A sum over pairs up to a letter may take minutes to work out. *)
  If[branched[held[[2]]] || Quiet@TimeConstrained[branched[ReleaseHold[held[[2]]]], 4, True], Return[False, Module]];
  (* Every part of an expression as it is written, before anything cancels. *)
  parts[x_] := Cases[x, s_ /; ! MatchQ[Unevaluated[s], _Equal | _Unequal | _Less | _Greater | _LessEqual | _GreaterEqual | _Inequality | _And | _Or |
      _Not | _Element | _Alternatives | _List | _Hold | _Function] :> Hold[s], {0, Infinity}];
  variants = {held};
  If[functions =!= {},
    AppendTo[variants, held /. Thread[functions -> Table[With[{c = (10 k + 7)/10}, Function[c]], {k, Length[functions]}]]]];
  AnyTrue[Range[Length[variants]], Function[which,
    TimeConstrained[Quiet@Module[{variant = variants[[which]], c, e, g, names, grew, vars, found, written, inside, real},
      {c, e} = ReleaseHold /@ Take[variant, 2];
      (* With a function fixed, the claim is about all values of its arguments, so none may be chosen to make it true. *)
      If[which > 1, c = Simplify[c]];
      g = DeleteCases[Flatten[(List @@ Last[variant]) /. And -> List], True];
      names[x_] := DeleteDuplicates@Cases[x, s_ /; MatchQ[s, _Subscript] || named[s], {0, Infinity}];
      (* A fact about other quantities holds whatever these are. *)
      vars = names[{c, e}];
      While[(grew = Union[vars, Flatten[names /@ Select[g, IntersectingQ[names[#], vars] &]]]) =!= Sort[vars], vars = grew];
      g = Select[g, IntersectingQ[names[#], vars] &];
      If[! FreeQ[{c, e, g}, Dot | NonCommutativeMultiply | Matrices | Vectors | Arrays | Derivative | D | Integrate | Sum | Product | Limit |
            Transpose | ConjugateTranspose | Tr | Det | Inverse | Commutator | Anticommutator] || e === True || c === False || which > 1 && c =!= True,
        False,
        written = Select[parts[variant], ! FreeQ[#, Alternatives @@ vars] &];
        (* Asked for where the parts have a value, so that what is found is not at a gap. *)
        inside = Join[
          Cases[variant, Power[u_, n_ /; TrueQ[n < 0]] | Times[___, Power[u_, -1], ___] :> Unequal[u, 0], {0, Infinity}],
          Cases[variant, Log[u_] | Log[_, u_] :> u > 0, {0, Infinity}]];
        found = FindInstance[And @@ Join[g, {c, ! e}, inside], vars, Reals, 5];
        real[value_] := NumericQ[value] && TrueQ[Abs[Im[value]] < 10^-20];
        MatchQ[found, {{___Rule}, ___}] && AnyTrue[found, Function[point,
          AllTrue[written, real[N[ReleaseHold[# /. point], 30]] &]]]]], 4, False]]]];
