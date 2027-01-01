import Foundation
import ImageProcessing
import XCTest

final class NonDestructiveEditorTests: XCTestCase {
    func testEditHistoryStackUndoRedoAndReset() {
        var stack = EditHistoryStack()
        XCTAssertFalse(stack.canUndo)
        XCTAssertFalse(stack.canRedo)
        XCTAssertTrue(stack.currentRecipe.isIdentity)

        let step1 = ImageEditRecipe(exposureEV: 0.45, shadows: 0.30)
        stack.push(step1)
        XCTAssertTrue(stack.canUndo)
        XCTAssertFalse(stack.canRedo)
        XCTAssertEqual(stack.currentRecipe, step1)

        let step2 = ProcessingPreset.filmicNeutral.recipe
        stack.push(step2)
        XCTAssertEqual(stack.undoStack.count, 2)
        XCTAssertEqual(stack.currentRecipe, step2)

        // Undo returns to step1
        let afterUndo = stack.undo()
        XCTAssertEqual(afterUndo, step1)
        XCTAssertTrue(stack.canRedo)

        // Redo returns to step2
        let afterRedo = stack.redo()
        XCTAssertEqual(afterRedo, step2)
        XCTAssertFalse(stack.canRedo)

        // Reset pushes identity onto stack so Reset itself is undoable
        let afterReset = stack.resetToOriginal()
        XCTAssertTrue(afterReset.isIdentity)
        XCTAssertTrue(stack.canUndo)

        let undoReset = stack.undo()
        XCTAssertEqual(undoReset, step2)
    }

    func testEditHistoryStackEnforcesMaxHistoryCount() {
        var stack = EditHistoryStack(maxHistoryCount: 3)
        for idx in 1...6 {
            stack.push(ImageEditRecipe(exposureEV: Double(idx) * 0.1))
        }
        XCTAssertEqual(stack.undoStack.count, 3)
        XCTAssertEqual(stack.currentRecipe.exposureEV, 0.6, accuracy: 0.0001)
    }

    func testEditRecipeStorePersistsReloadsAndCleansIdentitySidecar() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinalCamRecipeStoreTests_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = EditRecipeStore(storageDirectory: tempDir)
        let assetID = "LOCAL-ASSET/1234-ABCD"

        // Default when missing is identity
        let initial = await store.loadRecipe(for: assetID)
        XCTAssertTrue(initial.isIdentity)

        // Save custom recipe and reload
        let edited = ImageEditRecipe(
            exposureEV: 0.35,
            highlights: -0.40,
            shadows: 0.25,
            contrast: 1.08,
            vibrance: 0.15,
            warmthKelvinShift: 350.0,
            sharpening: 0.25,
            filmGrain: 0.18,
            skinSmoothing: 0.20,
            textureProtection: 0.85
        )
        try await store.saveRecipe(edited, for: assetID)

        let reloaded = await store.loadRecipe(for: assetID)
        XCTAssertEqual(reloaded, edited)

        // Saving identity cleans up the sidecar file
        try await store.saveRecipe(.identity, for: assetID)
        let afterReset = await store.loadRecipe(for: assetID)
        XCTAssertTrue(afterReset.isIdentity)
    }
}
