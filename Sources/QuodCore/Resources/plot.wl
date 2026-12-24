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
   full, graphic, shownLabel, varLabel, names, listed, logs, style,
   plainLabel, texLabel, evalGrid, toReal, buildLineSeries, buildParametricSeries, seriesData, out},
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
    If[! AllTrue[vars, Head[#] === symHead &], fail["A variable to plot over is not a plain name."]];
    (* A variable is never also given a value. *)
    rules = DeleteCases[Join[List @@ defs, List @@ values], Verbatim[RuleDelayed][s_, _] /; MemberQ[vars, Unevaluated[s]]];
    substitute[h_] := Nest[# /. rules &, h, Length[rules]];
    If[rules =!= {} && AnyTrue[rules[[All, 1]], ! FreeQ[substitute[Hold @@ {#}], #] &], fail["The definitions refer to each other in a circle."]];

    bounds = Table[Quiet@N[ReleaseHold[substitute[Extract[ranges, {i}, Hold] /. Hold[{_, a_, b_}] :> Hold[{a, b}]]]], {i, Length[ranges]}];
    If[! AllTrue[bounds, MatchQ[#, {a_Real, b_Real} /; a < b] &], fail["A range to plot over is not two numbers in order, once the values are put in."]];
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
        _, fail["The quantity is complex, which this kind of plot cannot show."]]];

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

    plainLabel[e_] := Module[{s},
      s = (HoldComplete @@ {named[e]}) /. HoldForm[inner_] :> inner;
      s = First[s /. HoldComplete[inner_] :> HoldComplete[ToString[Unevaluated[inner], InputForm, CharacterEncoding -> "Unicode"]]];
      StringReplace[s, {
        RegularExpression["\\bcap([A-Z])\\b"] -> "$1",
        RegularExpression["Subscript\\[([^,\\]]+),\\s*([^\\]]+)\\]"] -> "$1_$2"
      }]];
    texLabel[e_] := tex[e];
    evalGrid[e_, v_, xs_] := Module[{raw},
      raw = Quiet@Check[N[e /. v -> xs], $Failed];
      If[ListQ[raw] && Length[raw] === Length[xs], raw, Table[Quiet@N[e /. v -> x], {x, xs}]]];
    toReal[val_] := Module[{nv = Quiet@N[val], rv},
      If[NumericQ[nv] && FreeQ[nv, DirectedInfinity | Indeterminate] && Abs[Im[nv]] <= 10^-9 (Abs[nv] + 10^-30),
        rv = Quiet@N[Re[nv]];
        If[NumberQ[rv] && Abs[rv] < 10^100, rv, Indeterminate],
        Indeterminate]];

    buildLineSeries[] := Module[{v = vars[[1]], lo1 = N[lo[[1]]], hi1 = N[hi[[1]]], baseX, baseYs, curvesPairs, allY, yMin, yMax, ySpan, yMid, seriesList},
      baseX = If[logs[[1]],
        Table[Exp[Log[lo1] + (Log[hi1] - Log[lo1]) k / 399.0], {k, 0, 399}],
        N@Subdivide[lo1, hi1, 399]];
      baseYs = Table[toReal /@ evalGrid[exprs[[i]], v, baseX], {i, Length[exprs]}];
      curvesPairs = Table[
        Module[{baseY = baseYs[[i]], finiteY, spanR, steep, chosen, extraX, extraY, pairs},
          finiteY = Select[baseY, NumberQ[#] && (!logs[[2]] || # > 0) &];
          spanR = If[Length[finiteY] >= 2,
            Max[Subtract @@ Reverse@Quantile[finiteY, {0.02, 0.98}], 10^-12],
            1.0];
          steep = Reap[Do[
            With[{y0 = baseY[[k]], y1 = baseY[[k + 1]]},
              If[NumberQ[y0] && NumberQ[y1],
                If[Abs[y1 - y0] > 0.05 spanR, Sow[{k, Abs[y1 - y0]}]],
                If[NumberQ[y0] || NumberQ[y1], Sow[{k, 10^6 spanR}]]]],
            {k, Length[baseX] - 1}]][[2]];
          steep = If[steep === {}, {}, First[steep]];
          chosen = If[Length[steep] > 40, First /@ MaximalBy[steep, #[[2]] &, 40], First /@ steep];
          extraX = Flatten@Table[
            With[{x0 = baseX[[k]], x1 = baseX[[k + 1]]},
              Table[If[logs[[1]],
                Exp[Log[x0] + (Log[x1] - Log[x0]) j / 5.0],
                x0 + (x1 - x0) j / 5.0], {j, 1, 4}]],
            {k, chosen}];
          pairs = Transpose[{baseX, baseY}];
          If[extraX =!= {},
            extraY = toReal /@ evalGrid[exprs[[i]], v, extraX];
            pairs = Join[pairs, Transpose[{extraX, extraY}]]];
          SortBy[pairs, First]],
        {i, Length[exprs]}];
      (* Compute robust Y bounds from the uniform base grid so adaptive points clustered near poles do not skew quantiles. *)
      allY = Flatten@Map[Function[ys, Select[ys, NumberQ[#] && (!logs[[2]] || # > 0) &]], baseYs];
      If[allY === {}, Return[Null]];
      If[logs[[2]],
        With[{loY = Min[allY], hiY = Max[allY]},
          {yMin, yMax} = If[hiY <= loY, {loY / 2.0, hiY * 2.0}, {loY / 1.1, hiY * 1.1}]],
        With[{loY = Min[allY], hiY = Max[allY], q = Quantile[allY, {0.02, 0.98}]},
          With[{p2 = q[[1]], p98 = q[[2]], spanR = Max[q[[2]] - q[[1]], 10^-12]},
            {yMin, yMax} = Which[
              (hiY - loY) > 20 spanR + 10^-12, {p2 - 0.08 spanR, p98 + 0.08 spanR},
              hiY <= loY, {loY - Max[Abs[loY] 0.1, 1.0], hiY + Max[Abs[loY] 0.1, 1.0]},
              True, {loY - 0.04 (hiY - loY), hiY + 0.04 (hiY - loY)}]]]];
      ySpan = Max[yMax - yMin, 10^-12];
      yMid = 0.5 (yMin + yMax);
      seriesList = Table[
        Module[{pairs = curvesPairs[[i]], segs = {}, cur = {}, prev = None, breakNow},
          Do[
            With[{x = p[[1]], y = p[[2]]},
              If[!NumberQ[x] || !NumberQ[y] || (logs[[1]] && x <= 0) || (logs[[2]] && y <= 0) ||
                 (!logs[[2]] && (y < yMin - 5.0 ySpan || y > yMax + 5.0 ySpan)),
                If[Length[cur] >= 2, AppendTo[segs, cur]];
                cur = {}; prev = None,
                breakNow = False;
                If[prev =!= None,
                  With[{y0 = prev[[2]]},
                    breakNow = If[logs[[2]],
                      Abs[Log10[y] - Log10[y0]] > 3.0,
                      Abs[y - y0] > 3.0 ySpan || (Abs[y - y0] > 1.5 ySpan &&
                        (y0 < yMin || y0 > yMax || y < yMin || y > yMax || (y0 - yMid) (y - yMid) < 0))]]];
                If[breakNow,
                  If[Length[cur] >= 2, AppendTo[segs, cur]];
                  cur = {}];
                AppendTo[cur, {N[x], N[y]}];
                prev = {x, y}]],
            {p, pairs}];
          If[Length[cur] >= 2, AppendTo[segs, cur]];
          <|"label" -> plainLabel[names[[i]]], "latex" -> texLabel[names[[i]]], "segments" -> segs|>],
        {i, Length[exprs]}];
      If[!AnyTrue[seriesList, Length[#["segments"]] > 0 &], Return[Null]];
      <|"xLabel" -> plainLabel[HoldForm @@ {vars[[1]]}],
        "xLatex" -> texLabel[HoldForm @@ {vars[[1]]}],
        "yLabel" -> "", "yLatex" -> "",
        "parameterLabel" -> "", "parameterLatex" -> "",
        "logX" -> logs[[1]], "logY" -> logs[[2]],
        "xMin" -> lo1, "xMax" -> hi1,
        "yMin" -> N[yMin], "yMax" -> N[yMax],
        "series" -> seriesList|>];

    buildParametricSeries[] := Module[{v = vars[[1]], ts, xs, ys, validPairs, loX, hiX, loY, hiY, padX, padY, xMin, xMax, yMin, yMax, jumpLim, segs = {}, cur = {}, prev = None},
      ts = N@Subdivide[N[lo[[1]]], N[hi[[1]]], 499];
      xs = toReal /@ evalGrid[exprs[[1]], v, ts];
      ys = toReal /@ evalGrid[exprs[[2]], v, ts];
      validPairs = Select[Transpose[{xs, ys, ts}], NumberQ[#[[1]]] && NumberQ[#[[2]]] &];
      If[Length[validPairs] < 2, Return[Null]];
      {loX, hiX} = MinMax[validPairs[[All, 1]]];
      {loY, hiY} = MinMax[validPairs[[All, 2]]];
      padX = If[hiX <= loX, Max[Abs[loX] 0.1, 1.0], 0.05 (hiX - loX)];
      padY = If[hiY <= loY, Max[Abs[loY] 0.1, 1.0], 0.05 (hiY - loY)];
      {xMin, xMax} = {loX - padX, hiX + padX};
      {yMin, yMax} = {loY - padY, hiY + padY};
      jumpLim = 2.5 Max[xMax - xMin, yMax - yMin, 10^-12];
      Do[
        With[{x = xs[[k]], y = ys[[k]], t = ts[[k]]},
          If[!NumberQ[x] || !NumberQ[y],
            If[Length[cur] >= 2, AppendTo[segs, cur]];
            cur = {}; prev = None,
            If[prev =!= None && Sqrt[(x - prev[[1]])^2 + (y - prev[[2]])^2] > jumpLim,
              If[Length[cur] >= 2, AppendTo[segs, cur]];
              cur = {}];
            AppendTo[cur, {N[x], N[y], N[t]}];
            prev = {x, y}]],
        {k, Length[ts]}];
      If[Length[cur] >= 2, AppendTo[segs, cur]];
      If[segs === {}, Return[Null]];
      <|"xLabel" -> plainLabel[names[[1]]],
        "xLatex" -> texLabel[names[[1]]],
        "yLabel" -> plainLabel[names[[2]]],
        "yLatex" -> texLabel[names[[2]]],
        "parameterLabel" -> plainLabel[HoldForm @@ {vars[[1]]}],
        "parameterLatex" -> texLabel[HoldForm @@ {vars[[1]]}],
        "logX" -> False, "logY" -> False,
        "xMin" -> N[xMin], "xMax" -> N[xMax],
        "yMin" -> N[yMin], "yMax" -> N[yMax],
        "series" -> {<|"label" -> plainLabel[names[[1]]] <> ", " <> plainLabel[names[[2]]],
                       "latex" -> "(" <> texLabel[names[[1]]] <> ", " <> texLabel[names[[2]]] <> ")",
                       "segments" -> segs|>}|>];

    seriesData = Quiet@TimeConstrained[
      Which[
        kind === "line", buildLineSeries[],
        kind === "parametric" && Length[exprs] == 2, buildParametricSeries[],
        True, Null],
      8, Null];

    out = <|"graphic" -> Style[Show[graphic, style], LightDark -> "Light"], "notes" -> notes,
      "plotted" -> (text /@ exprs), "tex" -> shownTeX|>;
    If[AssociationQ[seriesData], out["seriesData"] = seriesData];
    out,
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
    out = KeyDrop[out, {"graphic", "seriesData"}]];
  FromCharacterCode[ToCharacterCode[ExportString[out, "RawJSON", "Compact" -> True]], "UTF-8"]
];
