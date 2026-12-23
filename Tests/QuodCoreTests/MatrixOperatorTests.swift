import Foundation
import XCTest
@testable import QuodCore

final class MatrixOperatorUnitTests: XCTestCase {
    func testPlannerSyntaxCoversMatricesAndNonCommutingOperators() {
        XCTAssertTrue(Planner.syntax.contains("Matrices[{m, n}, Complexes]"))
        XCTAssertTrue(Planner.syntax.contains("Vectors[n, Complexes]"))
        XCTAssertTrue(Planner.syntax.contains("HermitianMatrixQ[H]"))
        XCTAssertTrue(Planner.syntax.contains("UnitaryMatrixQ[U]"))
        XCTAssertTrue(Planner.syntax.contains("NonCommutativeMultiply"))
        XCTAssertTrue(Planner.syntax.contains("**"))
        XCTAssertFalse(Planner.syntax.contains("can't be checked as ordinary products"))
    }

    func testCheckerJudgeFormatsMatrixAndOperatorNumericVerdicts() {
        let step = PlannedStep(id: 1, left: "A", right: "B")

        let mat = Checker.judge(
            step,
            .object([
                "tag": .string("NUMERIC_OK"),
                "points": .number(7),
                "domainKind": .string("matrices"),
                "sizes": .string("2×2–4×4"),
                "only": .string(""),
            ]),
            without: nil, context: [], missing: []
        )
        XCTAssertEqual(mat.verdict, .numeric)
        XCTAssertTrue(mat.finding.contains("7 random matrix tests (2×2–4×4)"), mat.finding)

        let op = Checker.judge(
            step,
            .object([
                "tag": .string("NUMERIC_OK"),
                "points": .number(4),
                "domainKind": .string("operators"),
                "only": .string(""),
            ]),
            without: nil, context: [], missing: []
        )
        XCTAssertEqual(op.verdict, .numeric)
        XCTAssertTrue(op.finding.contains("4 truncated operator tests"), op.finding)

        let scalar = Checker.judge(
            step,
            .object([
                "tag": .string("NUMERIC_OK"),
                "points": .number(8),
                "only": .string(""),
            ]),
            without: nil, context: [], missing: []
        )
        XCTAssertEqual(scalar.verdict, .numeric)
        XCTAssertTrue(scalar.finding.contains("Agrees at 8 test points"), scalar.finding)
    }

    func testCheckerTidyCleansNonCommutativeAndMatrixExpTeX() {
        XCTAssertEqual(Checker.tidy(#"a\text{**}b"#), #"a \cdot b"#)
        XCTAssertEqual(Checker.tidy(#"\text{MatrixExp}[i H]"#), #"\exp[i H]"#)
    }

    func testScriptCallForMatrixAndOperatorSteps() {
        let matStep = PlannedStep(id: 1, left: "Transpose[A . B]", right: "Transpose[B] . Transpose[A]")
        let matCtx = [
            ContextItem(id: "m1", kind: .domain, latex: "A \\in \\mathbb{C}^{m\\times k}", wolfram: "Element[A, Matrices[{m, k}, Complexes]]", grounding: .paper(page: 1)),
            ContextItem(id: "m2", kind: .domain, latex: "B \\in \\mathbb{C}^{k\\times m}", wolfram: "Element[B, Matrices[{k, m}, Complexes]]", grounding: .paper(page: 1)),
        ]
        let wlMat = Checker.call(steps: [matStep], context: matCtx)
        XCTAssertTrue(wlMat.contains("Transpose[A . B]"), wlMat)
        XCTAssertTrue(wlMat.contains("Matrices[{m, k}, Complexes]"), wlMat)

        let opStep = PlannedStep(id: 2, left: "a ** ConjugateTranspose[a]^3 - ConjugateTranspose[a]^3 ** a", right: "3 ConjugateTranspose[a]^2")
        let opCtx = [
            ContextItem(id: "r1", kind: .relation, latex: "[a, a^\\dagger] = 1", wolfram: "a ** ConjugateTranspose[a] - ConjugateTranspose[a] ** a == 1", grounding: .paper(page: 1)),
        ]
        let wlOp = Checker.call(steps: [opStep], context: opCtx)
        XCTAssertTrue(wlOp.contains("ConjugateTranspose[a]"), wlOp)
        XCTAssertTrue(wlOp.contains("**"), wlOp)
    }
}

final class MatrixOperatorWolframTests: XCTestCase {
    private func runSteps(_ steps: [(left: String, right: String?, claim: String?)], context: [ContextItem] = []) async throws -> [StepResult] {
        try XCTSkipIf(WolframRunner.kernels.isEmpty, "No Wolfram kernel")
        let planned = steps.enumerated().map { idx, spec -> PlannedStep in
            PlannedStep(id: idx + 1, left: spec.left, right: spec.right ?? "", claim: spec.claim)
        }
        return try await Checker.run(steps: planned, context: context, missing: [], with: WolframRunner()).results
    }

    private func domain(_ code: String) -> ContextItem {
        ContextItem(id: code, kind: .domain, latex: code, wolfram: code, grounding: .paper(page: 1))
    }

    private func relation(_ code: String) -> ContextItem {
        ContextItem(id: code, kind: .relation, latex: code, wolfram: code, grounding: .paper(page: 1))
    }

    func testUnstatedMatrixSizesAreWrittenAsLetters() async throws {
        let results = try await runSteps([(left: "ConjugateTranspose[H]", right: "Transpose[H]", claim: nil)])
        let result = try XCTUnwrap(results.first)
        XCTAssertEqual(result.verdict, .conditional, result.finding)
        XCTAssertFalse(result.finding.contains("dm"), result.finding)
        XCTAssertTrue(result.finding.contains("H"), result.finding)
    }

    func testMatrixSymbolicAndRandomizedIdentities() async throws {
        let ctx = [
            domain("Element[A, Matrices[{m, k}, Complexes]]"),
            domain("Element[B, Matrices[{k, m}, Complexes]]"),
            domain("Element[Umat, Matrices[{m, k}, Complexes]]"),
            domain("Element[Vmat, Matrices[{k, m}, Complexes]]"),
            domain("Element[P0, Matrices[{m, m}, Complexes]]"),
            domain("Element[Cmat, Matrices[{k, k}, Complexes]]"),
            domain("Det[P0] != 0"),
            domain("Det[Cmat] != 0"),
            domain("HermitianMatrixQ[H]"),
            domain("PositiveDefiniteMatrixQ[P]"),
            domain("Element[v, Vectors[n, Complexes]]"),
            domain("Element[uvec, Vectors[n, Reals]]"),
            domain("Element[vvec, Vectors[n, Reals]]"),
            domain("Element[Smat, Matrices[{n, n}, Reals]]"),
            domain("Det[Smat] != 0"),
            domain("Element[X, Matrices[{n, n}, Complexes]]"),
            domain("Element[Y, Matrices[{n, n}, Complexes]]"),
            relation("X . Y == Y . X"),
        ]
        let results = try await runSteps([
            ("Transpose[A . B]", "Transpose[B] . Transpose[A]", nil),
            ("ConjugateTranspose[A . B]", "ConjugateTranspose[B] . ConjugateTranspose[A]", nil),
            ("Tr[A . B]", "Tr[B . A]", nil),
            ("Det[IdentityMatrix[m] + A . B]", "Det[IdentityMatrix[k] + B . A]", nil),
            ("Inverse[P0 + Umat . Cmat . Vmat]", "Inverse[P0] - Inverse[P0] . Umat . Inverse[Inverse[Cmat] + Vmat . Inverse[P0] . Umat] . Vmat . Inverse[P0]", nil),
            ("Inverse[Smat + uvec . Transpose[vvec]]", "Inverse[Smat] - (Inverse[Smat] . uvec . Transpose[vvec] . Inverse[Smat]) / (1 + Transpose[vvec] . Inverse[Smat] . uvec)", nil),
            ("ConjugateTranspose[MatrixExp[I H]] . MatrixExp[I H]", "IdentityMatrix[n]", nil),
            ("", nil, "UnitaryMatrixQ[MatrixExp[I H]]"),
            ("", nil, "ConjugateTranspose[v] . P . v > 0"),
            ("MatrixExp[X + Y]", "MatrixExp[X] . MatrixExp[Y]", nil),
        ], context: ctx)

        XCTAssertEqual(results[0].verdict, .verified, results[0].finding)
        XCTAssertEqual(results[1].verdict, .verified, results[1].finding)
        XCTAssertEqual(results[2].verdict, .verified, results[2].finding)
        XCTAssertEqual(results[3].verdict, .numeric, results[3].finding)
        XCTAssertTrue(results[3].finding.contains("random matrix"), results[3].finding)
        XCTAssertEqual(results[4].verdict, .numeric, results[4].finding)
        XCTAssertEqual(results[5].verdict, .numeric, results[5].finding)
        XCTAssertEqual(results[6].verdict, .numeric, results[6].finding)
        XCTAssertEqual(results[7].verdict, .numeric, results[7].finding)
        XCTAssertEqual(results[8].verdict, .numeric, results[8].finding)
        XCTAssertEqual(results[9].verdict, .numeric, results[9].finding)
    }

    func testMatrixCounterexamplesAndConditionals() async throws {
        let results = try await runSteps([
            ("A . B", "B . A", nil),
            ("MatrixExp[A + B]", "MatrixExp[A] . MatrixExp[B]", nil),
            ("Inverse[A . B]", "Inverse[A] . Inverse[B]", nil),
            ("ConjugateTranspose[MatrixExp[H]] . MatrixExp[H]", "IdentityMatrix[n]", nil),
            ("A . B - B . A", "B . A - A . B", nil),
            ("Transpose[A]", "ConjugateTranspose[A]", nil),
        ], context: [domain("HermitianMatrixQ[H]")])

        XCTAssertEqual(results[0].verdict, .wrong, results[0].finding)
        XCTAssertEqual(results[1].verdict, .wrong, results[1].finding)
        XCTAssertTrue(results[1].finding.contains("A.B=B.A") || results[1].finding.contains("B"), results[1].finding)
        XCTAssertEqual(results[2].verdict, .wrong, results[2].finding)
        XCTAssertEqual(results[3].verdict, .wrong, results[3].finding)
        XCTAssertEqual(results[4].verdict, .wrong, results[4].finding)
        XCTAssertTrue(results[4].finding.contains("opposite signs") || results[4].finding.contains("-1"), results[4].finding)
        XCTAssertEqual(results[5].verdict, .conditional, results[5].finding)
    }

    func testNonCommutingOperatorsSymbolicCounterexamplesAndFock() async throws {
        let free = try await runSteps([
            ("(a + b) ** (a + b)", "a ** a + a ** b + b ** a + b ** b", nil),
            ("Commutator[a, b ** c]", "Commutator[a, b] ** c + b ** Commutator[a, c]", nil),
            ("Commutator[a, Commutator[b, c]] + Commutator[b, Commutator[c, a]] + Commutator[c, Commutator[a, b]]", "0", nil),
            ("(a + b) ** (a + b)", "a ** a + 2 a ** b + b ** b", nil),
        ])
        XCTAssertEqual(free.map(\.verdict), [.verified, .verified, .verified, .wrong], free.map(\.finding).description)

        let boson = try await runSteps([
            ("a ** ConjugateTranspose[a]^3 - ConjugateTranspose[a]^3 ** a", "3 ConjugateTranspose[a]^2", nil),
            ("a ** ConjugateTranspose[a]^3 - ConjugateTranspose[a]^3 ** a", "2 ConjugateTranspose[a]^2", nil),
            ("MatrixExp[alpha ConjugateTranspose[a] - Conjugate[alpha] a] ** a ** MatrixExp[-(alpha ConjugateTranspose[a] - Conjugate[alpha] a)]", "a - alpha", nil),
        ], context: [relation("a ** ConjugateTranspose[a] - ConjugateTranspose[a] ** a == 1")])
        XCTAssertEqual(boson.map(\.verdict), [.verified, .wrong, .numeric], boson.map(\.finding).description)
        XCTAssertTrue(boson[2].finding.contains("truncated operator"), boson[2].finding)

        let qm = try await runSteps([
            ("x ** p^2 - p^2 ** x", "2 I hbar p", nil),
            ("x ** p^2 - p^2 ** x", "-2 I hbar p", nil),
        ], context: [relation("x ** p - p ** x == I hbar")])
        XCTAssertEqual(qm.map(\.verdict), [.verified, .wrong], qm.map(\.finding).description)

        let fermion = try await runSteps([
            ("(ConjugateTranspose[c] ** c) ** (ConjugateTranspose[c] ** c)", "ConjugateTranspose[c] ** c", nil),
        ], context: [
            relation("c ** ConjugateTranspose[c] + ConjugateTranspose[c] ** c == 1"),
            relation("c ** c == 0"),
            relation("ConjugateTranspose[c] ** ConjugateTranspose[c] == 0"),
        ])
        XCTAssertEqual(fermion[0].verdict, .verified, fermion[0].finding)

        let pauli = try await runSteps([
            ("sx ** sy", "I sz", nil),
        ], context: [
            relation("sx ** sy == I sz"),
            relation("sy ** sz == I sx"),
            relation("sz ** sx == I sy"),
            relation("sx ** sx == 1"),
            relation("sy ** sy == 1"),
            relation("sz ** sz == 1"),
        ])
        XCTAssertEqual(pauli[0].verdict, .verified, pauli[0].finding)
    }

    func testSubscriptsAndConcreteListRegression() async throws {
        let sub = try await runSteps([
            (#"ConjugateTranspose[MatrixExp[I Subscript[H, 0]]] . MatrixExp[I Subscript[H, 0]]"#, "IdentityMatrix[n]", nil),
            (#"Subscript[a, 1] ** ConjugateTranspose[Subscript[a, 1]] - ConjugateTranspose[Subscript[a, 1]] ** Subscript[a, 1]"#, "1", nil),
        ], context: [
            domain(#"HermitianMatrixQ[Subscript[H, 0]]"#),
            relation(#"Subscript[a, 1] ** ConjugateTranspose[Subscript[a, 1]] - ConjugateTranspose[Subscript[a, 1]] ** Subscript[a, 1] == 1"#),
        ])
        XCTAssertEqual(sub[0].verdict, .numeric, sub[0].finding)
        XCTAssertEqual(sub[1].verdict, .verified, sub[1].finding)

        let concrete = try await runSteps([
            ("{{1, 2}, {3, 4}} . {{a}, {b}}", "{{a + 2 b}, {3 a + 4 b}}", nil),
        ])
        XCTAssertEqual(concrete[0].verdict, .verified, concrete[0].finding)
    }

    func testAdditionalMatrixClassesShapesAndContradictions() async throws {
        // Orthogonal (including det = -1)
        let ortho = try await runSteps([
            ("Transpose[Q] . Q", "IdentityMatrix[n]", nil),
            ("Det[Q]", "1", nil),
        ], context: [domain("OrthogonalMatrixQ[Q]")])
        XCTAssertEqual(ortho[0].verdict, .numeric, ortho[0].finding)
        XCTAssertEqual(ortho[1].verdict, .wrong, ortho[1].finding)

        // PSD vs PD
        let psd = try await runSteps([
            ("", nil, "ConjugateTranspose[v] . S . v >= 0"),
            ("", nil, "Det[S] > 0"),
        ], context: [
            domain("PositiveSemidefiniteMatrixQ[S]"),
            domain("Element[v, Vectors[n, Complexes]]"),
        ])
        XCTAssertEqual(psd[0].verdict, .numeric, psd[0].finding)
        XCTAssertEqual(psd[1].verdict, .wrong, psd[1].finding)

        let pdDet = try await runSteps([
            ("", nil, "Det[P] > 0"),
        ], context: [domain("PositiveDefiniteMatrixQ[P]")])
        XCTAssertEqual(pdDet[0].verdict, .numeric, pdDet[0].finding)

        // Symmetric, Antisymmetric, Antihermitian, Diagonal, Normal, Projector, Involution
        let classes = try await runSteps([
            ("Transpose[Sym]", "Sym", nil),
            ("Transpose[Asym]", "-Asym", nil),
            ("Tr[Asym]", "0", nil),
            ("ConjugateTranspose[MatrixExp[Ah]] . MatrixExp[Ah]", "IdentityMatrix[n]", nil),
            ("D1 . D2", "D2 . D1", nil),
            ("ConjugateTranspose[Nmat] . Nmat", "Nmat . ConjugateTranspose[Nmat]", nil),
            ("Proj . (IdentityMatrix[n] - Proj)", "0", nil),
            ("Inverse[Inv]", "Inv", nil),
        ], context: [
            domain("SymmetricMatrixQ[Sym]"),
            domain("AntisymmetricMatrixQ[Asym]"),
            domain("AntihermitianMatrixQ[Ah]"),
            domain("DiagonalMatrixQ[D1]"),
            domain("DiagonalMatrixQ[D2]"),
            domain("NormalMatrixQ[Nmat]"),
            relation("Proj . Proj == Proj"),
            relation("Inv . Inv == IdentityMatrix[n]"),
        ])
        XCTAssertEqual(classes[0].verdict, .verified, classes[0].finding)
        XCTAssertEqual(classes[1].verdict, .verified, classes[1].finding)
        XCTAssertEqual(classes[2].verdict, .numeric, classes[2].finding)
        XCTAssertEqual(classes[3].verdict, .numeric, classes[3].finding)
        XCTAssertEqual(classes[4].verdict, .numeric, classes[4].finding)
        XCTAssertEqual(classes[5].verdict, .numeric, classes[5].finding)
        XCTAssertEqual(classes[6].verdict, .numeric, classes[6].finding)
        XCTAssertEqual(classes[7].verdict, .numeric, classes[7].finding)

        // Kronecker mixed-product identity & PseudoInverse
        let kron = try await runSteps([
            ("KroneckerProduct[A, B] . KroneckerProduct[Cmat, Dmat]", "KroneckerProduct[A . Cmat, B . Dmat]", nil),
            ("KroneckerProduct[A, B] . KroneckerProduct[Cmat, Dmat]", "KroneckerProduct[A . Dmat, B . Cmat]", nil),
        ], context: [
            domain("Element[A, Matrices[{n, n}, Complexes]]"),
            domain("Element[B, Matrices[{n, n}, Complexes]]"),
            domain("Element[Cmat, Matrices[{n, n}, Complexes]]"),
            domain("Element[Dmat, Matrices[{n, n}, Complexes]]"),
        ])
        XCTAssertEqual(kron[0].verdict, .numeric, kron[0].finding)
        XCTAssertEqual(kron[1].verdict, .wrong, kron[1].finding)

        let pinv = try await runSteps([
            ("A . PseudoInverse[A] . A", "A", nil),
        ], context: [domain("Element[A, Matrices[{m, k}, Complexes]]")])
        XCTAssertEqual(pinv[0].verdict, .numeric, pinv[0].finding)

        // Concrete incompatible shapes -> SHAPES (unchecked)
        let badShape = try await runSteps([
            ("A . B", "B . A", nil),
        ], context: [
            domain("Element[A, Matrices[{2, 3}, Complexes]]"),
            domain("Element[B, Matrices[{4, 2}, Complexes]]"),
        ])
        XCTAssertEqual(badShape[0].verdict, .unchecked, badShape[0].finding)

        // Contradictory matrix assumptions -> CONTRADICTORY (unchecked)
        let clash = try await runSteps([
            ("A", "A", nil),
        ], context: [
            domain("PositiveDefiniteMatrixQ[A]"),
            domain("AntihermitianMatrixQ[A]"),
        ])
        XCTAssertEqual(clash[0].verdict, .unchecked, clash[0].finding)
        XCTAssertTrue(clash[0].finding.lowercased().contains("contradict"), clash[0].finding)
    }

    func testMultiModeBosonsAndAngularMomentumLieAlgebra() async throws {
        let twoMode = try await runSteps([
            ("Commutator[a ** b, ConjugateTranspose[a] ** ConjugateTranspose[b]]",
             "ConjugateTranspose[a] ** a + ConjugateTranspose[b] ** b + 1", nil),
        ], context: [
            relation("a ** ConjugateTranspose[a] - ConjugateTranspose[a] ** a == 1"),
            relation("b ** ConjugateTranspose[b] - ConjugateTranspose[b] ** b == 1"),
            relation("a ** b - b ** a == 0"),
            relation("a ** ConjugateTranspose[b] - ConjugateTranspose[b] ** a == 0"),
            relation("ConjugateTranspose[a] ** b - b ** ConjugateTranspose[a] == 0"),
            relation("ConjugateTranspose[a] ** ConjugateTranspose[b] - ConjugateTranspose[b] ** ConjugateTranspose[a] == 0"),
        ])
        XCTAssertEqual(twoMode[0].verdict, .verified, twoMode[0].finding)

        let su2 = try await runSteps([
            ("Commutator[Jx^2 + Jy^2 + Jz^2, Jz]", "0", nil),
            ("Commutator[Jx, Jy^2]", "I hbar (Jy ** Jz + Jz ** Jy)", nil),
            ("Commutator[Jx, Jy^2]", "-I hbar (Jy ** Jz + Jz ** Jy)", nil),
        ], context: [
            relation("Jx ** Jy - Jy ** Jx == I hbar Jz"),
            relation("Jy ** Jz - Jz ** Jy == I hbar Jx"),
            relation("Jz ** Jx - Jx ** Jz == I hbar Jy"),
        ])
        XCTAssertEqual(su2.map(\.verdict), [.verified, .verified, .wrong], su2.map(\.finding).description)

        // Regression from live Terra quodcheck: LLM placed commutator relation in step.equations
        var bosonEqStep = PlannedStep(id: 1, left: "a ** ConjugateTranspose[a]^3 - ConjugateTranspose[a]^3 ** a", right: "3 ConjugateTranspose[a]^2")
        bosonEqStep.equations = ["comm"]
        var qmEqStep = PlannedStep(id: 2, left: "x ** p^2 - p^2 ** x", right: "-2 I hbar p")
        qmEqStep.equations = ["xp"]
        let eqCtx = [
            ContextItem(id: "comm", kind: .relation, latex: "[a, a^\\dagger] = 1", wolfram: "a ** ConjugateTranspose[a] - ConjugateTranspose[a] ** a == 1", grounding: .paper(page: 1)),
            ContextItem(id: "xp", kind: .relation, latex: "[x, p] = i\\hbar", wolfram: "x ** p - p ** x == I hbar", grounding: .paper(page: 1)),
            domain("Element[hbar, Reals]"),
        ]
        let eqRes = try await Checker.run(steps: [bosonEqStep, qmEqStep], context: eqCtx, missing: [], with: WolframRunner()).results
        XCTAssertEqual(eqRes[0].verdict, .verified, eqRes[0].finding)
        XCTAssertEqual(eqRes[1].verdict, .wrong, eqRes[1].finding)
    }
}

final class MatrixOperatorSymPyTests: XCTestCase {
    private func runSteps(_ steps: [(left: String, right: String?, claim: String?)], context: [ContextItem] = []) async throws -> [StepResult] {
        guard (await SymPyRunner.resolvePython(requirePlot: false)) != nil else {
            throw XCTSkip("SymPy environment not installed")
        }
        let planned = steps.enumerated().map { idx, spec -> PlannedStep in
            PlannedStep(id: idx + 1, left: spec.left, right: spec.right ?? "", claim: spec.claim)
        }
        return try await Checker.run(steps: planned, context: context, missing: [], with: SymPyRunner()).results
    }

    private func domain(_ code: String) -> ContextItem {
        ContextItem(id: code, kind: .domain, latex: code, wolfram: code, grounding: .paper(page: 1))
    }

    private func relation(_ code: String) -> ContextItem {
        ContextItem(id: code, kind: .relation, latex: code, wolfram: code, grounding: .paper(page: 1))
    }

    func testMatrixSymbolicAndRandomizedIdentitiesSymPy() async throws {
        let ctx = [
            domain("Element[A, Matrices[{m, k}, Complexes]]"),
            domain("Element[B, Matrices[{k, m}, Complexes]]"),
            domain("Element[Umat, Matrices[{m, k}, Complexes]]"),
            domain("Element[Vmat, Matrices[{k, m}, Complexes]]"),
            domain("Element[P0, Matrices[{m, m}, Complexes]]"),
            domain("Element[Cmat, Matrices[{k, k}, Complexes]]"),
            domain("Det[P0] != 0"),
            domain("Det[Cmat] != 0"),
            domain("HermitianMatrixQ[H]"),
            domain("PositiveDefiniteMatrixQ[P]"),
            domain("Element[v, Vectors[n, Complexes]]"),
            domain("Element[uvec, Vectors[n, Reals]]"),
            domain("Element[vvec, Vectors[n, Reals]]"),
            domain("Element[Smat, Matrices[{n, n}, Reals]]"),
            domain("Det[Smat] != 0"),
            domain("Element[X, Matrices[{n, n}, Complexes]]"),
            domain("Element[Y, Matrices[{n, n}, Complexes]]"),
            relation("X . Y == Y . X"),
        ]
        let results = try await runSteps([
            ("Transpose[A . B]", "Transpose[B] . Transpose[A]", nil),
            ("ConjugateTranspose[A . B]", "ConjugateTranspose[B] . ConjugateTranspose[A]", nil),
            ("Tr[A . B]", "Tr[B . A]", nil),
            ("Det[IdentityMatrix[m] + A . B]", "Det[IdentityMatrix[k] + B . A]", nil),
            ("Inverse[P0 + Umat . Cmat . Vmat]", "Inverse[P0] - Inverse[P0] . Umat . Inverse[Inverse[Cmat] + Vmat . Inverse[P0] . Umat] . Vmat . Inverse[P0]", nil),
            ("Inverse[Smat + uvec . Transpose[vvec]]", "Inverse[Smat] - (Inverse[Smat] . uvec . Transpose[vvec] . Inverse[Smat]) / (1 + Transpose[vvec] . Inverse[Smat] . uvec)", nil),
            ("ConjugateTranspose[MatrixExp[I H]] . MatrixExp[I H]", "IdentityMatrix[n]", nil),
            ("", nil, "UnitaryMatrixQ[MatrixExp[I H]]"),
            ("", nil, "ConjugateTranspose[v] . P . v > 0"),
            ("MatrixExp[X + Y]", "MatrixExp[X] . MatrixExp[Y]", nil),
        ], context: ctx)

        XCTAssertEqual(results[0].verdict, .verified, results[0].finding)
        XCTAssertEqual(results[1].verdict, .verified, results[1].finding)
        XCTAssertEqual(results[2].verdict, .verified, results[2].finding)
        XCTAssertEqual(results[3].verdict, .numeric, results[3].finding)
        XCTAssertTrue(results[3].finding.contains("random matrix"), results[3].finding)
        XCTAssertEqual(results[4].verdict, .numeric, results[4].finding)
        XCTAssertEqual(results[5].verdict, .numeric, results[5].finding)
        XCTAssertEqual(results[6].verdict, .numeric, results[6].finding)
        XCTAssertEqual(results[7].verdict, .numeric, results[7].finding)
        XCTAssertEqual(results[8].verdict, .numeric, results[8].finding)
        XCTAssertEqual(results[9].verdict, .numeric, results[9].finding)
    }

    func testMatrixCounterexamplesAndConditionalsSymPy() async throws {
        let results = try await runSteps([
            ("A . B", "B . A", nil),
            ("MatrixExp[A + B]", "MatrixExp[A] . MatrixExp[B]", nil),
            ("Inverse[A . B]", "Inverse[A] . Inverse[B]", nil),
            ("ConjugateTranspose[MatrixExp[H]] . MatrixExp[H]", "IdentityMatrix[n]", nil),
            ("A . B - B . A", "B . A - A . B", nil),
            ("Transpose[A]", "ConjugateTranspose[A]", nil),
        ], context: [domain("HermitianMatrixQ[H]")])

        XCTAssertEqual(results[0].verdict, .wrong, results[0].finding)
        XCTAssertEqual(results[1].verdict, .wrong, results[1].finding)
        XCTAssertEqual(results[2].verdict, .wrong, results[2].finding)
        XCTAssertEqual(results[3].verdict, .wrong, results[3].finding)
        XCTAssertEqual(results[4].verdict, .wrong, results[4].finding)
        XCTAssertTrue(results[4].finding.contains("opposite signs") || results[4].finding.contains("-1"), results[4].finding)
        XCTAssertEqual(results[5].verdict, .conditional, results[5].finding)
    }

    func testNonCommutingOperatorsSymPy() async throws {
        let free = try await runSteps([
            ("(a + b) ** (a + b)", "a ** a + a ** b + b ** a + b ** b", nil),
            ("Commutator[a, b ** c]", "Commutator[a, b] ** c + b ** Commutator[a, c]", nil),
            ("Commutator[a, Commutator[b, c]] + Commutator[b, Commutator[c, a]] + Commutator[c, Commutator[a, b]]", "0", nil),
            ("(a + b) ** (a + b)", "a ** a + 2 a ** b + b ** b", nil),
        ])
        XCTAssertEqual(free.map(\.verdict), [.verified, .verified, .verified, .wrong], free.map(\.finding).description)

        let boson = try await runSteps([
            ("a ** ConjugateTranspose[a]^3 - ConjugateTranspose[a]^3 ** a", "3 ConjugateTranspose[a]^2", nil),
            ("a ** ConjugateTranspose[a]^3 - ConjugateTranspose[a]^3 ** a", "2 ConjugateTranspose[a]^2", nil),
            ("MatrixExp[alpha ConjugateTranspose[a] - Conjugate[alpha] a] ** a ** MatrixExp[-(alpha ConjugateTranspose[a] - Conjugate[alpha] a)]", "a - alpha", nil),
        ], context: [relation("a ** ConjugateTranspose[a] - ConjugateTranspose[a] ** a == 1")])
        XCTAssertEqual(boson.map(\.verdict), [.verified, .wrong, .numeric], boson.map(\.finding).description)
        XCTAssertTrue(boson[2].finding.contains("truncated operator"), boson[2].finding)

        let qm = try await runSteps([
            ("x ** p^2 - p^2 ** x", "2 I hbar p", nil),
            ("x ** p^2 - p^2 ** x", "-2 I hbar p", nil),
        ], context: [relation("x ** p - p ** x == I hbar")])
        XCTAssertEqual(qm.map(\.verdict), [.verified, .wrong], qm.map(\.finding).description)

        let fermion = try await runSteps([
            ("(ConjugateTranspose[c] ** c) ** (ConjugateTranspose[c] ** c)", "ConjugateTranspose[c] ** c", nil),
        ], context: [
            relation("c ** ConjugateTranspose[c] + ConjugateTranspose[c] ** c == 1"),
            relation("c ** c == 0"),
            relation("ConjugateTranspose[c] ** ConjugateTranspose[c] == 0"),
        ])
        XCTAssertEqual(fermion[0].verdict, .verified, fermion[0].finding)

        let pauli = try await runSteps([
            ("sx ** sy", "I sz", nil),
        ], context: [
            relation("sx ** sy == I sz"),
            relation("sy ** sz == I sx"),
            relation("sz ** sx == I sy"),
            relation("sx ** sx == 1"),
            relation("sy ** sy == 1"),
            relation("sz ** sz == 1"),
        ])
        XCTAssertEqual(pauli[0].verdict, .verified, pauli[0].finding)
    }

    func testSubscriptsAndConcreteListRegressionSymPy() async throws {
        let sub = try await runSteps([
            (#"ConjugateTranspose[MatrixExp[I Subscript[H, 0]]] . MatrixExp[I Subscript[H, 0]]"#, "IdentityMatrix[n]", nil),
            (#"Subscript[a, 1] ** ConjugateTranspose[Subscript[a, 1]] - ConjugateTranspose[Subscript[a, 1]] ** Subscript[a, 1]"#, "1", nil),
        ], context: [
            domain(#"HermitianMatrixQ[Subscript[H, 0]]"#),
            relation(#"Subscript[a, 1] ** ConjugateTranspose[Subscript[a, 1]] - ConjugateTranspose[Subscript[a, 1]] ** Subscript[a, 1] == 1"#),
        ])
        XCTAssertEqual(sub[0].verdict, .numeric, sub[0].finding)
        XCTAssertEqual(sub[1].verdict, .verified, sub[1].finding)

        let concrete = try await runSteps([
            ("{{1, 2}, {3, 4}} . {{a}, {b}}", "{{a + 2 b}, {3 a + 4 b}}", nil),
        ])
        XCTAssertEqual(concrete[0].verdict, .verified, concrete[0].finding)
    }

    func testAdditionalMatrixClassesShapesAndContradictionsSymPy() async throws {
        // Orthogonal (including det = -1)
        let ortho = try await runSteps([
            ("Transpose[Q] . Q", "IdentityMatrix[n]", nil),
            ("Det[Q]", "1", nil),
        ], context: [domain("OrthogonalMatrixQ[Q]")])
        XCTAssertEqual(ortho[0].verdict, .numeric, ortho[0].finding)
        XCTAssertEqual(ortho[1].verdict, .wrong, ortho[1].finding)

        // PSD vs PD
        let psd = try await runSteps([
            ("", nil, "ConjugateTranspose[v] . S . v >= 0"),
            ("", nil, "Det[S] > 0"),
        ], context: [
            domain("PositiveSemidefiniteMatrixQ[S]"),
            domain("Element[v, Vectors[n, Complexes]]"),
        ])
        XCTAssertEqual(psd[0].verdict, .numeric, psd[0].finding)
        XCTAssertEqual(psd[1].verdict, .wrong, psd[1].finding)

        let pdDet = try await runSteps([
            ("", nil, "Det[P] > 0"),
        ], context: [domain("PositiveDefiniteMatrixQ[P]")])
        XCTAssertEqual(pdDet[0].verdict, .numeric, pdDet[0].finding)

        // Symmetric, Antisymmetric, Antihermitian, Diagonal, Normal, Projector, Involution
        let classes = try await runSteps([
            ("Transpose[Sym]", "Sym", nil),
            ("Transpose[Asym]", "-Asym", nil),
            ("Tr[Asym]", "0", nil),
            ("ConjugateTranspose[MatrixExp[Ah]] . MatrixExp[Ah]", "IdentityMatrix[n]", nil),
            ("D1 . D2", "D2 . D1", nil),
            ("ConjugateTranspose[Nmat] . Nmat", "Nmat . ConjugateTranspose[Nmat]", nil),
            ("Proj . (IdentityMatrix[n] - Proj)", "0", nil),
            ("Inverse[Inv]", "Inv", nil),
        ], context: [
            domain("SymmetricMatrixQ[Sym]"),
            domain("AntisymmetricMatrixQ[Asym]"),
            domain("AntihermitianMatrixQ[Ah]"),
            domain("DiagonalMatrixQ[D1]"),
            domain("DiagonalMatrixQ[D2]"),
            domain("NormalMatrixQ[Nmat]"),
            relation("Proj . Proj == Proj"),
            relation("Inv . Inv == IdentityMatrix[n]"),
        ])
        XCTAssertEqual(classes[0].verdict, .verified, classes[0].finding)
        XCTAssertEqual(classes[1].verdict, .verified, classes[1].finding)
        XCTAssertEqual(classes[2].verdict, .numeric, classes[2].finding)
        XCTAssertEqual(classes[3].verdict, .numeric, classes[3].finding)
        XCTAssertEqual(classes[4].verdict, .numeric, classes[4].finding)
        XCTAssertEqual(classes[5].verdict, .numeric, classes[5].finding)
        XCTAssertEqual(classes[6].verdict, .numeric, classes[6].finding)
        XCTAssertEqual(classes[7].verdict, .numeric, classes[7].finding)

        // Kronecker mixed-product identity & PseudoInverse
        let kron = try await runSteps([
            ("KroneckerProduct[A, B] . KroneckerProduct[Cmat, Dmat]", "KroneckerProduct[A . Cmat, B . Dmat]", nil),
            ("KroneckerProduct[A, B] . KroneckerProduct[Cmat, Dmat]", "KroneckerProduct[A . Dmat, B . Cmat]", nil),
        ], context: [
            domain("Element[A, Matrices[{n, n}, Complexes]]"),
            domain("Element[B, Matrices[{n, n}, Complexes]]"),
            domain("Element[Cmat, Matrices[{n, n}, Complexes]]"),
            domain("Element[Dmat, Matrices[{n, n}, Complexes]]"),
        ])
        XCTAssertEqual(kron[0].verdict, .numeric, kron[0].finding)
        XCTAssertEqual(kron[1].verdict, .wrong, kron[1].finding)

        let pinv = try await runSteps([
            ("A . PseudoInverse[A] . A", "A", nil),
        ], context: [domain("Element[A, Matrices[{m, k}, Complexes]]")])
        XCTAssertEqual(pinv[0].verdict, .numeric, pinv[0].finding)

        // Concrete incompatible shapes -> SHAPES (unchecked)
        let badShape = try await runSteps([
            ("A . B", "B . A", nil),
        ], context: [
            domain("Element[A, Matrices[{2, 3}, Complexes]]"),
            domain("Element[B, Matrices[{4, 2}, Complexes]]"),
        ])
        XCTAssertEqual(badShape[0].verdict, .unchecked, badShape[0].finding)

        // Contradictory matrix assumptions -> CONTRADICTORY (unchecked)
        let clash = try await runSteps([
            ("A", "A", nil),
        ], context: [
            domain("PositiveDefiniteMatrixQ[A]"),
            domain("AntihermitianMatrixQ[A]"),
        ])
        XCTAssertEqual(clash[0].verdict, .unchecked, clash[0].finding)
        XCTAssertTrue(clash[0].finding.lowercased().contains("contradict"), clash[0].finding)
    }

    func testMultiModeBosonsAndAngularMomentumLieAlgebraSymPy() async throws {
        let twoMode = try await runSteps([
            ("Commutator[a ** b, ConjugateTranspose[a] ** ConjugateTranspose[b]]",
             "ConjugateTranspose[a] ** a + ConjugateTranspose[b] ** b + 1", nil),
        ], context: [
            relation("a ** ConjugateTranspose[a] - ConjugateTranspose[a] ** a == 1"),
            relation("b ** ConjugateTranspose[b] - ConjugateTranspose[b] ** b == 1"),
            relation("a ** b - b ** a == 0"),
            relation("a ** ConjugateTranspose[b] - ConjugateTranspose[b] ** a == 0"),
            relation("ConjugateTranspose[a] ** b - b ** ConjugateTranspose[a] == 0"),
            relation("ConjugateTranspose[a] ** ConjugateTranspose[b] - ConjugateTranspose[b] ** ConjugateTranspose[a] == 0"),
        ])
        XCTAssertEqual(twoMode[0].verdict, .verified, twoMode[0].finding)

        let su2 = try await runSteps([
            ("Commutator[Jx^2 + Jy^2 + Jz^2, Jz]", "0", nil),
            ("Commutator[Jx, Jy^2]", "I hbar (Jy ** Jz + Jz ** Jy)", nil),
            ("Commutator[Jx, Jy^2]", "-I hbar (Jy ** Jz + Jz ** Jy)", nil),
        ], context: [
            relation("Jx ** Jy - Jy ** Jx == I hbar Jz"),
            relation("Jy ** Jz - Jz ** Jy == I hbar Jx"),
            relation("Jz ** Jx - Jx ** Jz == I hbar Jy"),
        ])
        XCTAssertEqual(su2.map(\.verdict), [.verified, .verified, .wrong], su2.map(\.finding).description)
    }

    func testSymPyStandaloneScriptForMatrixAndOperatorSteps() async throws {
        guard (await SymPyRunner.resolvePython(requirePlot: false)) != nil else {
            throw XCTSkip("SymPy environment not installed")
        }
        let matRun = try await Checker.run(
            steps: [PlannedStep(id: 1, left: "Transpose[A . B]", right: "Transpose[B] . Transpose[A]")],
            context: [
                domain("Element[A, Matrices[{m, k}, Complexes]]"),
                domain("Element[B, Matrices[{k, m}, Complexes]]"),
            ],
            missing: [],
            with: SymPyRunner()
        )
        XCTAssertTrue(matRun.standaloneScript.contains("A @ B"), matRun.standaloneScript)
        XCTAssertTrue(matRun.standaloneScript.contains(".T"), matRun.standaloneScript)

        let opRun = try await Checker.run(
            steps: [PlannedStep(id: 1, left: "a ** ConjugateTranspose[a]^3 - ConjugateTranspose[a]^3 ** a", right: "3 ConjugateTranspose[a]^2")],
            context: [relation("a ** ConjugateTranspose[a] - ConjugateTranspose[a] ** a == 1")],
            missing: [],
            with: SymPyRunner()
        )
        XCTAssertEqual(opRun.standaloneScript.contains(".H"), true)
        // Plain symbols do not stand for matrices or operators, so nothing of these is run.
        for script in [matRun.standaloneScript, opRun.standaloneScript] {
            XCTAssertTrue(script.split(separator: "\n").allSatisfy { $0.hasPrefix("#") }, script)
        }
    }

    func testCommutatorInStepEquationsSymPy() async throws {
        guard (await SymPyRunner.resolvePython(requirePlot: false)) != nil else {
            throw XCTSkip("SymPy environment not installed")
        }
        var bosonEqStep = PlannedStep(id: 1, left: "a ** ConjugateTranspose[a]^3 - ConjugateTranspose[a]^3 ** a", right: "3 ConjugateTranspose[a]^2")
        bosonEqStep.equations = ["comm"]
        var qmEqStep = PlannedStep(id: 2, left: "x ** p^2 - p^2 ** x", right: "-2 I hbar p")
        qmEqStep.equations = ["xp"]
        let eqCtx = [
            ContextItem(id: "comm", kind: .relation, latex: "[a, a^\\dagger] = 1", wolfram: "a ** ConjugateTranspose[a] - ConjugateTranspose[a] ** a == 1", grounding: .paper(page: 1)),
            ContextItem(id: "xp", kind: .relation, latex: "[x, p] = i\\hbar", wolfram: "x ** p - p ** x == I hbar", grounding: .paper(page: 1)),
            domain("Element[hbar, Reals]"),
        ]
        let eqRes = try await Checker.run(steps: [bosonEqStep, qmEqStep], context: eqCtx, missing: [], with: SymPyRunner()).results
        XCTAssertEqual(eqRes[0].verdict, .verified, eqRes[0].finding)
        XCTAssertEqual(eqRes[1].verdict, .wrong, eqRes[1].finding)
    }
}
