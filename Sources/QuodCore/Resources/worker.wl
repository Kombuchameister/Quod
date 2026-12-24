(* Disposable per-request Wolfram Language worker, from Manicule's Wolfram host.
   Started by WolframRunner in a macOS sandbox (sandbox.sb) with a scrubbed environment,
   reads one request JSON from QUOD_WOLFRAM_REQ, runs the code in an isolated context with forbidden contexts
   and host symbols blocked, writes the result JSON to QUOD_WOLFRAM_RES, and exits. *)

Begin["QuodHost`"];

$daemonMode = Environment["QUOD_WOLFRAM_DAEMON"] === "1";
$reqPath = Environment["QUOD_WOLFRAM_REQ"];
$resPath = Environment["QUOD_WOLFRAM_RES"];
$timeLimit = Replace[Quiet@ToExpression[Environment["QUOD_WOLFRAM_TIME_LIMIT"]], Except[_Integer?Positive] -> 30];
$memoryLimit = Replace[Quiet@ToExpression[Environment["QUOD_WOLFRAM_MEMORY_LIMIT"]], Except[_Integer?Positive] -> 2*^9];

Quiet[SetEnvironment[{"QUOD_WOLFRAM_DAEMON" -> None, "QUOD_WOLFRAM_REQ" -> None, "QUOD_WOLFRAM_RES" -> None,
  "QUOD_WOLFRAM_TIME_LIMIT" -> None, "QUOD_WOLFRAM_MEMORY_LIMIT" -> None}]];

If[!$daemonMode && (!StringQ[$reqPath] || $reqPath === "" || !StringQ[$resPath] || $resPath === ""),
  Print["QUOD_WOLFRAM_REQ and QUOD_WOLFRAM_RES must be set."]; Exit[1]];

(* Functions that reach outside the kernel, inspect/mutate contexts or symbol tables, or build code from strings past this check. *)
$blocked = {"Run", "RunProcess", "StartProcess", "KillProcess", "Import", "ImportString", "ImportByteArray", "Get", "Needs",
  "Read", "ReadList", "ReadLine", "ReadString", "ReadByteArray", "OpenRead", "OpenWrite", "OpenAppend", "Put", "PutAppend",
  "Export", "Save", "DumpSave", "DeleteFile", "DeleteDirectory", "CreateDirectory", "CreateFile", "CopyFile",
  "RenameFile", "SetDirectory", "FileNames", "URLRead", "URLExecute", "URLFetch", "URLSubmit", "URLDownload", "URLSave",
  "SystemOpen", "Install", "LinkLaunch", "LinkCreate", "LinkConnect", "ExternalEvaluate", "StartExternalSession",
  "SocketConnect", "SocketListen", "SocketOpen", "SendMail", "Quit", "Exit", "ToExpression", "Symbol", "MakeExpression",
  "Uncompress", "BinaryDeserialize", "BinaryWrite", "WriteString", "Write", "CloudDeploy", "CloudEvaluate", "CloudPut",
  "CloudGet", "Environment", "SetEnvironment", "Names", "Definition", "LibraryFunctionLoad", "Interpreter", "Databin",
  "ServiceConnect", "ServiceExecute", "ResourceFunction", "ResourceObject", "LocalSubmit", "ParallelEvaluate",
  "LaunchKernels", "RemoteEvaluate", "SystemCredential", "Encrypt", "Decrypt",
  "$ScriptCommandLine", "$CommandLine", "$Context", "$ContextPath", "Context", "Contexts",
  "Begin", "BeginPackage", "End", "EndPackage", "Unprotect", "Protect", "SetAttributes", "Attributes",
  "OwnValues", "DownValues", "UpValues", "SubValues", "FormatValues", "DefaultValues", "NValues",
  "ClearAll", "Remove", "BinaryRead", "BinaryReadList", "BinarySerialize", "Find", "FindList", "Splice", "Encode", "FullDefinition",
  "OpenTemporary", "InputStream", "OutputStream", "StringToStream", "SetStreamPosition", "WriteLine", "Streams", "$Input", "$Output",
  "ToHeldExpression", "SemanticImport", "SemanticImportString", "SemanticInterpretation", "Input", "InputString", "ChoiceDialog",
  "RawBoxes", "DynamicBox", "ButtonBox", "HTMLSave", "TeXSave", "ConvertToPostScript", "CopyToClipboard", "Hyperlink", "Speak", "SpokenString",
  "AudioCapture", "AudioRecord", "CurrentImage", "CurrentScreenImage", "CurrentNotebookImage", "ImageCapture", "FindGeoLocation", "HostLookup",
  "NetworkPacketCapture", "NetworkPacketRecording", "NetworkPacketTrace", "ForeignFunctionLoad", "CompilationTarget", "$CompilationTarget",
  "SystemOptions", "SetSystemOptions", "SessionSubmit", "LocalEvaluate", "LocalObject", "LocalSymbol", "LocalCache", "InitializationValue",
  "CloseKernels", "AbortKernels", "Kernels", "KernelEvaluate", "KernelExecute", "KernelObject", "DistributeDefinitions", "SetSharedVariable", "SetSharedFunction",
  "FreeformEvaluate", "WolframAlpha", "Unset", "ClearAttributes", "GetEnvironment", "SendMessage", "Reinstall", "Uninstall", "InstallService",
  "ProcessObject", "ProcessConnection", "ProcessDirectory", "ProcessEnvironment", "ProcessInformation", "ProcessStatus", "Processes", "SystemProcesses",
  "$Pre", "$Post", "$PreRead", "$PrePrint", "$Epilog", "$NewMessage", "$NewSymbol", "$SyntaxHandler", "$InitializationContexts"};

(* The same by families, since each version adds to them: whatever is named for files, folders, connections, services, other kernels or templates. *)
$blockedFamilies = RegularExpression["\\$?(Cloud|Socket|Service|Resource|Remote|Device|URL|HTTP|Channel|LLM|Chat|Mail|Blockchain|External|Compiler|Link|" <>
  "Import(?!ance)|FrontEnd|Persisten|Parallel|Task|Dialog|RawMemory|Web|SystemCredential|SystemOpen|SystemInstall|SystemGet|SystemDialog).*|" <>
  ".*(File|Notebook|Paclet|Database|Databin|Directory|Template|Library|FunctionCompile|CompiledComponent|ScheduledTask|AsynchronousTask|Archive|StreamMethod).*|" <>
  ".*(URL|Dialog|Session|Submit)"];
$notBlocked = {"LinkRankCentrality", "Parallelogram", "Parallelepiped", "ParallelAxisPlot", "WeberE"};

blockedNames[names_List] := Union[Intersection[names, $blocked],
  Complement[Select[names, StringMatchQ[#, $blockedFamilies] && NameQ["System`" <> #] &], $notBlocked]];

symbolNames[held_] := DeleteDuplicates @ Cases[held, s_Symbol :> SymbolName[Unevaluated[s]], {0, Infinity}, Heads -> True];

forbiddenContexts[held_, allowed_String] := DeleteDuplicates @ Cases[
  held,
  s_Symbol /; !MemberQ[{"System`", allowed}, Context[Unevaluated[s]]] :>
    Context[Unevaluated[s]] <> SymbolName[Unevaluated[s]],
  {0, Infinity}, Heads -> True];

(* Where code that doesn't parse goes wrong, for the assistant to fix it. *)
parseError[code_String] := With[{n = SyntaxLength[code], length = StringLength[code]},
  If[n > length,
    "The code does not parse as Wolfram Language: it ends before it is complete (a bracket, brace or quote left open?).",
    "The code does not parse as Wolfram Language: it stops making sense at character " <> ToString[n + 1] <> " of " <>
      ToString[length] <> ", after \"" <> StringTake[code, {Max[1, n - 20], Max[1, n]}] <> "\"."]];

(* TeX for a result. A result that holds only under conditions is shown with them, not in TeXForm's box. *)
texOf[ConditionalExpression[value_, condition_]] :=
  ToString[TeXForm[value]] <> "\\quad \\text{for } " <> ToString[TeXForm[condition]];
texOf[result_] := ToString[TeXForm[result]];

(* What comes back unchanged when Wolfram can't do it. *)
$unevaluated = (Integrate | Sum | Product | Limit | Solve | DSolve | NSolve | RSolve | Reduce | Minimize | Maximize |
  LaplaceTransform | InverseLaplaceTransform | FourierTransform | InverseFourierTransform | Residue | SeriesCoefficient)[___];

clip[s_String, n_Integer] := If[StringLength[s] > n, StringTake[s, n] <> " …", s];

run[code_String, assumptions_List: {}, limitOverride_: Automatic] := Module[{context = "QuodRun" <> ToString[$ModuleNumber] <> "`", effLimit, held, rawAssumps, badAssump, heldAssumps, bad, badCtx, data, result, answer, start},
  effLimit = Replace[limitOverride, Except[_Integer?Positive] -> $timeLimit];
  answer = Block[{$Context = context, $ContextPath = {"System`", context}, $MessagePrePrint = InputForm},
    held = If[SyntaxQ[code], Quiet[ToExpression[code, InputForm, Hold]], $Failed];
    (* Several expressions, one after the other, run in turn; the last gives the result. *)
    held = Replace[held, Hold[several__] /; Length[Hold[several]] > 1 :> Hold[CompoundExpression[several]]];
    rawAssumps = Select[assumptions, StringQ[#] && StringTrim[#] =!= "" &];
    badAssump = SelectFirst[rawAssumps, !SyntaxQ[#] &, None];
    heldAssumps = If[badAssump === None, Quiet[ToExpression[#, InputForm, Hold] & /@ rawAssumps], {}];
    Which[
      held === $Failed,
        <|"ok" -> False, "error" -> parseError[code], "messages" -> {}|>,
      badAssump =!= None || MemberQ[heldAssumps, $Failed],
        <|"ok" -> False, "error" -> "An assumption does not parse as Wolfram Language: " <> clip[ToString[If[badAssump =!= None, badAssump, ""]], 120], "messages" -> {}|>,
      (bad = blockedNames[DeleteDuplicates@Join[symbolNames[held], Flatten[symbolNames /@ heldAssumps]]]) =!= {},
        <|"ok" -> False, "error" -> "Not allowed on this host: " <> StringRiffle[bad, ", "] <>
          ". Only computation runs here: no files, processes or network.", "messages" -> {}|>,
      (badCtx = DeleteDuplicates@Join[forbiddenContexts[held, context], Flatten[forbiddenContexts[#, context] & /@ heldAssumps]]) =!= {},
        <|"ok" -> False, "error" -> "Not allowed on this host: " <> StringRiffle[badCtx, ", "] <>
          ". Only computation runs here: host and external contexts are forbidden.", "messages" -> {}|>,
      True,
        start = AbsoluteTime[];
        data = EvaluationData[TimeConstrained[MemoryConstrained[
          If[heldAssumps === {},
            ReleaseHold[held],
            With[{assumpExpr = With[{list = ReleaseHold /@ heldAssumps}, If[Length[list] == 1, First[list], And @@ list]]},
              Block[{$Assumptions = assumpExpr}, Assuming[assumpExpr, ReleaseHold[held]]]]],
          $memoryLimit, $memoryOut], effLimit, $timeOut]];
        result = data["Result"];
        Which[
          result === $timeOut,
            <|"ok" -> False, "error" -> "It ran past " <> ToString[effLimit] <> " seconds and was stopped.",
              "messages" -> (clip[StringTrim@StringReplace[#, Whitespace -> " "], 500] & /@ data["MessagesText"])|>,
          result === $memoryOut,
            <|"ok" -> False, "error" -> "It needed more than 2 GB of memory and was stopped.", "messages" -> {}|>,
          !FreeQ[result, _Pattern | _Blank],
            <|"ok" -> False, "error" -> "The code uses an underscore in a name, such as k_E: in Wolfram Language that " <>
              "makes a pattern, not a variable, so nothing was worked out. Write it as Subscript[k, \"E\"] and run it again.",
              "messages" -> {}|>,
          MatchQ[result, $unevaluated | ConditionalExpression[$unevaluated, _]],
            <|"ok" -> False, "error" -> "Wolfram could not work this out: it came back unchanged as " <>
              clip[ToString[result, InputForm], 300] <> ". Check the code, or give assumptions, and run it again; " <>
              "do not present this as a result.",
              "messages" -> (clip[StringTrim@StringReplace[#, Whitespace -> " "], 500] & /@ data["MessagesText"])|>,
          StringQ[result],
            <|"ok" -> True, "text" -> result, "seconds" -> Round[AbsoluteTime[] - start, 0.01], "version" -> $Version,
              "messages" -> (clip[StringTrim@StringReplace[#, Whitespace -> " "], 500] & /@ data["MessagesText"])|>,
          True,
            With[{cond = If[Head[result] === ConditionalExpression && Length[result] >= 2,
                <|"label" -> clip[ToString[TeXForm[result[[2]]]], 500], "wolfram" -> clip[ToString[result[[2]], InputForm], 500]|>,
                Missing[]]},
              Join[
                <|"ok" -> True,
                  "tex" -> If[result === Null, "", clip[texOf[result], 20000]],
                  "text" -> If[result === Null, "", clip[ToString[result, InputForm], 4000]],
                  "messages" -> (clip[StringTrim@StringReplace[#, Whitespace -> " "], 500] & /@ data["MessagesText"]),
                  "seconds" -> Round[AbsoluteTime[] - start, 0.01]|>,
                If[AssociationQ[cond], <|"condition" -> cond|>, <||>]]]]
    ]
  ];
  Quiet[Remove[context <> "*"]];
  answer
];

executeRequestFile[reqFile_String, resFile_String, limitOverride_: Automatic] := Module[{raw, body, code, rawAssumps, answer, outBytes, stream},
  raw = Quiet @ Check[Import[reqFile, "RawJSON"], $Failed];
  body = If[AssociationQ[raw], raw, <||>];
  code = Lookup[body, "code", Missing[]];
  rawAssumps = Replace[Lookup[body, "assumptions", {}], Except[_List] -> {}];
  answer = If[!StringQ[code] || StringTrim[code] === "",
    <|"ok" -> False, "error" -> "Send JSON with the code in \"code\".", "messages" -> {}|>,
    run[code, rawAssumps, limitOverride]];
  outBytes = ExportByteArray[answer, "RawJSON", "Compact" -> True];
  stream = OpenWrite[resFile, BinaryFormat -> True];
  BinaryWrite[stream, outBytes];
  Close[stream];
];

executeRequest[] := executeRequestFile[$reqPath, $resPath, $timeLimit];

daemonLoop[] := Module[{line, msg, reqFile, resFile, id, reqLimit},
  WriteString["stdout", "QUOD_READY\n"];
  While[True,
    line = Quiet@Check[InputString[""], EndOfFile];
    If[line === EndOfFile || !StringQ[line], Break[]];
    line = StringTrim[line];
    If[line === "", Continue[]];
    If[line === "QUIT", Break[]];
    msg = Quiet@Check[ImportString[line, "RawJSON"], $Failed];
    If[!AssociationQ[msg],
      WriteString["stdout", "QUOD_DONE 0\n"];
      Continue[]];
    reqFile = Lookup[msg, "req", ""];
    resFile = Lookup[msg, "res", ""];
    id = ToString[Lookup[msg, "id", "0"]];
    reqLimit = Replace[Lookup[msg, "timeLimit", $timeLimit], Except[_Integer?Positive] -> $timeLimit];
    If[StringQ[reqFile] && reqFile =!= "" && StringQ[resFile] && resFile =!= "",
      Quiet@Check[executeRequestFile[reqFile, resFile, reqLimit], Null]];
    If[MemoryInUse[] > 500*^6, Quiet@ClearSystemCache[]];
    WriteString["stdout", "QUOD_DONE " <> id <> "\n"];
  ];
];

End[];

(* Lock and protect host definitions before evaluating any submitted code. *)
Quiet[Scan[ToExpression[#, InputForm, Function[sym, SetAttributes[sym, {Protected, Locked}], HoldAll]] &, Names["QuodHost`*"]]];
If[QuodHost`$daemonMode, QuodHost`daemonLoop[], QuodHost`executeRequest[]];
Exit[0];
