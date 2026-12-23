(* Quod's plotter. Paste it with the call below it into Mathematica to repeat a plot: this is the script Quod ran.
   quodPlot[definitions, values, conditions, kind, ranges, expressions, labels, logX, logY]
     definitions  Hold[symbol :> value, ...], replaced in the expressions
     values       Hold[symbol :> number, ...], the numbers chosen for the constants
     conditions   Hold[predicate, ...], only checked against the values, and reported where they aren't met
     kind         "line", "parametric", "surface", "contour", "density", "vector" or "implicit"
     ranges       Hold[{variable, from, to}, ...]
     expressions  Hold[{...}]: the curves, the coordinates of a path, the field's components or the one surface
     labels       Hold[{...}], names for them
   quodRender draws it; without Export, quodPlot[...] itself gives the graphic. *)
quodPlot[defsIn_Hold, valuesIn_Hold, givenIn_Hold, kind_String, rangesIn_Hold, exprsIn_Hold, labelsIn_Hold, logX_, logY_] :=
  Module[{symHead, dummy, subs, loose, running, atoms, named, defs, values, given, ranges, exprs, labels, rules, vars, lo, hi, substitute,
   bounds, notes = {}, fail, points, at, sample, samples, isComplex, unbound, usable, spans, text, tex, shown, shownTeX, frame, peaks,
   full, graphic, shownLabel, varLabel, names, listed, logs, style},
  symHead = Head[Unevaluated[dummy]];
  fail[why_] := Throw[<|"error" -> why|>, "quod"];
  Catch[
    (* A subscripted name such as Subscript[w, 0] is a name of its own, so each gets a fresh symbol here and its own name
       back when shown. One with a running index, as in a sum, keeps it. *)
    subs = DeleteDuplicates@Cases[{defsIn, valuesIn, givenIn, rangesIn, exprsIn}, _Subscript, {0, Infinity}, Heads -> True];
    loose = DeleteDuplicates@Cases[{defsIn, valuesIn, rangesIn, exprsIn} /. _Subscript :> 1, s_ /; Head[Unevaluated[s]] === symHead :> Hold[s], {0, Infinity}];
    running = DeleteDuplicates[First /@ Select[subs, ! FreeQ[List @@ Rest[#], s_ /; Head[Unevaluated[s]] === symHead && MemberQ[loose, Hold[s]]] &]];
    atoms = Join[
      Map[With[{sub = #, fresh = Module[{s}, s]}, sub -> fresh] &, Select[subs, ! MemberQ[running, First[#]] &]],
      Map[With[{base = #, fresh = Module[{s}, s]}, Subscript[base, label__] :> fresh[label]] &, running]];
    {defs, values, given, ranges, exprs} = {defsIn, valuesIn, givenIn, rangesIn, exprsIn} /. atoms;
    labels = labelsIn;
    named[e_] := e //. (atoms /. {(a_ -> b_) :> (b -> a), (Verbatim[RuleDelayed][Subscript[base_, __], fresh_[__]]) :> (fresh[l__] :> Subscript[base, l])});

    vars = Table[Extract[ranges, {i, 1}], {i, Length[ranges]}];
    If[! AllTrue[vars, Head[#] === symHead &], fail["A variable to plot over isn't a plain name."]];
    (* A variable is never also given a value. *)
    rules = DeleteCases[Join[List @@ defs, List @@ values], Verbatim[RuleDelayed][s_, _] /; MemberQ[vars, Unevaluated[s]]];
    substitute[h_] := Nest[# /. rules &, h, Length[rules]];
    If[rules =!= {} && AnyTrue[rules[[All, 1]], ! FreeQ[substitute[Hold @@ {#}], #] &], fail["The definitions refer to each other in a circle."]];

    bounds = Table[Quiet@N[ReleaseHold[substitute[Extract[ranges, {i}, Hold] /. Hold[{_, a_, b_}] :> Hold[{a, b}]]]], {i, Length[ranges]}];
    If[! AllTrue[bounds, MatchQ[#, {a_Real, b_Real} /; a < b] &], fail["A range to plot over isn't two numbers in order, once the values are put in."]];
    logs = {TrueQ[logX] && MemberQ[{"line"}, kind], TrueQ[logY] && kind === "line"};
    If[logs[[1]] && bounds[[1, 1]] <= 0, fail["A logarithmic axis needs a range above zero."]];
    {lo, hi} = Transpose[bounds];

    exprs = Quiet@ReleaseHold[substitute[exprs]];
    If[! ListQ[exprs] || exprs === {}, fail["There is nothing to plot."]];

    (* Points inside the ranges, to see what the expressions give before drawing them. *)
    points = If[Length[vars] == 1, 41, 9];
    at = Tuples[Table[lo[[i]] + (hi[[i]] - lo[[i]]) (Range[points] - 0.5 + 0.0137) / points, {i, Length[vars]}]];
    sample[e_] := Quiet@TimeConstrained[Table[With[{p = Thread[vars -> at[[k]]]}, N[e /. p]], {k, Length[at]}], 12, {}];
    sample[Equal[a_, b_]] := sample[a - b];
    samples = sample /@ exprs;
    usable = Cases[#, _?NumericQ] & /@ samples;
    If[AnyTrue[usable, # === {} &],
      (* Names still standing for nothing: plain symbols, and functions that aren't Wolfram's own. *)
      unbound = DeleteDuplicates@Join[
        Cases[{exprs}, s_ /; Head[Unevaluated[s]] === symHead && ! NumericQ[s] &&
          ! MemberQ[Join[vars, {True, False, None, Infinity, Indeterminate, ComplexInfinity}], s], {0, Infinity}],
        Cases[{exprs}, e_ /; ! AtomQ[e] && Head[Head[e]] === symHead && ! NameQ["System`" <> ToString[Head[e]]] :> Head[e], {0, Infinity}]];
      fail["No value could be worked out anywhere in the range." <>
        If[unbound === {}, "", " Without a value or a definition: " <> StringRiffle[ToString[named[#], InputForm] & /@ unbound, ", "] <> "."]]];
    isComplex = AnyTrue[#, Function[v, Abs[Im[v]] > 10^-9 (Abs[v] + 10^-30)]] & /@ usable;

    listed = Table[Extract[labels, {1, i}, HoldForm], {i, If[MatchQ[labels, Hold[_List]], Length[First[labels, {}]], 0]}];
    names = PadRight[listed, Length[exprs], Table[With[{n = i}, HoldForm[n]], {i, Length[exprs]}]];
    (* What is drawn must be real. A complex curve becomes its real and imaginary parts, a complex surface its size. *)
    If[MemberQ[isComplex, True],
      Switch[kind,
        "line",
          {exprs, names} = Transpose[Join @@ MapThread[
            Function[{e, name, complex}, If[complex, {{Re[e], Re @@ {name}}, {Im[e], Im @@ {name}}}, {{e, name}}]],
            {exprs, names, isComplex}]];
          AppendTo[notes, "The quantity is complex, so its real and imaginary parts are drawn."],
        "surface" | "contour" | "density",
          exprs = Abs /@ exprs; names = Abs @@@ List /@ names;
          AppendTo[notes, "The quantity is complex, so its absolute value is drawn."],
        _, fail["The quantity is complex, which this kind of plot can't show."]]];

    (* Stated conditions that the chosen values don't meet. *)
    Do[With[{met = Quiet@ReleaseHold[substitute[Extract[given, {i}, Hold]]]},
      If[met === False, AppendTo[notes, "Not met by the values used: " <> ToString[Extract[named[given], {i}, HoldForm], InputForm]]]],
      {i, Length[given]}];

    text[e_] := StringTake[ToString[named[e], InputForm], UpTo[3000]];
    tex[e_] := Quiet@Check[StringTake[ToString[TeXForm[named[e]]], UpTo[3000]], ""];
    (* As shown in the window: with the definitions put in, but the constants still by name. *)
    shown = Block[{rules = List @@ defs}, Quiet@ReleaseHold[Nest[# /. rules &, exprsIn /. atoms, Length[rules]]]];
    shownTeX = tex /@ If[ListQ[shown], shown, {shown}];

    shownLabel[e_] := TraditionalForm[named[e] /. s_ /; Head[Unevaluated[s]] === symHead &&
      StringMatchQ[SymbolName[Unevaluated[s]], "cap" ~~ CharacterRange["A", "Z"]] :>
      With[{c = StringDrop[SymbolName[Unevaluated[s]], 3]}, DisplayForm[StyleBox[c, "TI"]] /; True]];
    varLabel[i_] := shownLabel[HoldForm @@ {vars[[i]]}];
    spans = Table[{vars[[i]], lo[[i]], hi[[i]]}, {i, Length[vars]}];
    style = {ImageSize -> 460, Background -> White};
    frame = {Frame -> True, FrameStyle -> GrayLevel[0.3]};

    (* The whole height of a sharp peak is shown; only a curve that grows without bound is cut off. *)
    peaks[e_] := Module[{v = vars[[1]], size, best, width, grid, values, first},
      size[x_] := With[{y = Quiet@N[e /. v -> x]}, If[NumericQ[y], Abs[y], 0]];
      grid = Table[lo[[1]] + (hi[[1]] - lo[[1]]) (k - 0.5) / 400, {k, 400}];
      best = First@MaximalBy[grid, size, 1]; first = size[best]; width = (hi[[1]] - lo[[1]]) / 400;
      Do[grid = Subdivide[best - width, best + width, 40]; best = First@MaximalBy[grid, size, 1]; width = width / 20, 5];
      size[best] <= 20 first + 10^-12];
    full = kind =!= "line" || TrueQ[TimeConstrained[AllTrue[exprs, peaks], 10, False]];

    graphic = With[{es = exprs, ns = shownLabel /@ names, range = If[full, All, Automatic]},
      Switch[kind,
        "line",
          With[{plot = Which[And @@ logs, LogLogPlot, logs[[1]], LogLinearPlot, logs[[2]], LogPlot, True, Plot]},
            plot[es, Evaluate[First[spans]], PlotRange -> range, PlotLegends -> Placed[LineLegend[ns], Below],
              Frame -> True, FrameLabel -> {varLabel[1], None}, PlotPoints -> 100, MaxRecursion -> 8]],
        "parametric",
          If[Length[es] >= 3,
            ParametricPlot3D[Take[es, 3], Evaluate[First[spans]], PlotRange -> All, AxesLabel -> Take[ns, 3], BoxRatios -> {1, 1, 0.8}],
            ParametricPlot[Take[es, 2], Evaluate[First[spans]], PlotRange -> All, Frame -> True, FrameLabel -> Take[ns, 2], AspectRatio -> 0.8, PlotPoints -> 100]],
        "surface",
          Plot3D[First[es], Evaluate[spans[[1]]], Evaluate[spans[[2]]], PlotRange -> All, PlotPoints -> 60, MaxRecursion -> 3,
            AxesLabel -> {varLabel[1], varLabel[2], First[ns]}, BoxRatios -> {1, 1, 0.6}, ColorFunction -> "ThermometerColors"],
        "contour",
          ContourPlot[First[es], Evaluate[spans[[1]]], Evaluate[spans[[2]]], PlotRange -> All, Contours -> 15, PlotPoints -> 40,
            FrameLabel -> {varLabel[1], varLabel[2]}, PlotLabel -> First[ns], PlotLegends -> Automatic],
        "density",
          DensityPlot[First[es], Evaluate[spans[[1]]], Evaluate[spans[[2]]], PlotRange -> All, PlotPoints -> 80,
            ColorFunction -> "SunsetColors", FrameLabel -> {varLabel[1], varLabel[2]}, PlotLabel -> First[ns], PlotLegends -> Automatic],
        "vector",
          If[Length[es] < 2, fail["A field needs two components."],
            StreamPlot[Take[es, 2], Evaluate[spans[[1]]], Evaluate[spans[[2]]], FrameLabel -> {varLabel[1], varLabel[2]}]],
        "implicit",
          ContourPlot[Evaluate[es], Evaluate[spans[[1]]], Evaluate[spans[[2]]], PlotPoints -> 60, MaxRecursion -> 3,
            FrameLabel -> {varLabel[1], varLabel[2]}, PlotLegends -> Placed[LineLegend[ns], Below]],
        _, fail["Unknown kind of plot."]]];

    <|"graphic" -> Style[Show[graphic, style], LightDark -> "Light"], "notes" -> notes,
      "plotted" -> (text /@ exprs), "tex" -> shownTeX|>,
    "quod"]];

(* The picture and what was drawn, as one string. *)
quodRender[result_] := Module[{out = result},
  If[KeyExistsQ[out, "graphic"],
    out["png"] = ExportString[out["graphic"], {"Base64", "PNG"}, ImageResolution -> 144, Background -> White];
    out = KeyDrop[out, "graphic"]];
  FromCharacterCode[ToCharacterCode[ExportString[out, "RawJSON", "Compact" -> True]], "UTF-8"]
];

(* Vector PDF export of the same plot graphic. *)
quodRenderPDF[result_] := Module[{out = result},
  If[KeyExistsQ[out, "graphic"],
    out["pdf"] = ExportString[out["graphic"], {"Base64", "PDF"}, Background -> White];
    out = KeyDrop[out, "graphic"]];
  FromCharacterCode[ToCharacterCode[ExportString[out, "RawJSON", "Compact" -> True]], "UTF-8"]
];
