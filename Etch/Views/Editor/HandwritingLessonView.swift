import OSLog
import PencilKit
import SwiftUI

private let lessonLog = Logger(subsystem: "com.cadenwarren.etch", category: "handwriting-lesson")

// One sitting that teaches Etch the writer's hand: each prompt is copied once, spaced out, so every character is
// learned with its label known. Lines that can't be split letter by letter are asked again rather than guessed.
struct HandwritingLessonView: View {
    @Environment(\.dismiss) private var dismiss
    let store: HandwritingStore
    @State private var index = 0
    @State private var drawing = PKDrawing()
    @State private var note: String?
    @State private var learning = false
    @State private var learnedTotal = 0

    static let prompts = [
        "0 1 2 3 4 5 6 7 8 9",
        "a b c d e f g h i j k l m",
        "n o p q r s t u v w x y z",
        "A B C D E F G H I J K L M",
        "N O P Q R S T U V W X Y Z",
        // Operators beside digits: the digits set the baseline the marks are measured from.
        "1 + 2 - 3 = 4",
        "( 5 ) [ 6 ] / 7 . 8 , 9",
        "x = 2 y = 3 z = 7",
        "12 + 47 = 59",
    ]

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text("Copy this once, with a little space between characters")
                    .font(.graphiteLabel(size: 16, relativeTo: .subheadline))
                    .foregroundStyle(GraphitePalette.graphiteSoft)
                Text(Self.prompts[index])
                    .font(.graphiteLabel(size: 34, relativeTo: .title))
                    .foregroundStyle(GraphitePalette.pencilBlue)
                    .accessibilityIdentifier("handwriting-lesson-prompt")
                LessonCanvas(drawing: $drawing)
                    .frame(height: 170)
                    .background(GraphitePalette.sheet, in: RoundedRectangle(cornerRadius: 4))
                    .overlay(alignment: .bottom) {
                        // A writing line, so the baseline the hand settles on is the writer's own.
                        Rectangle().fill(GraphitePalette.faint.opacity(0.5)).frame(height: 1).padding(.horizontal, 16).padding(.bottom, 52)
                    }
                    .accessibilityIdentifier("handwriting-lesson-canvas")
                if let note {
                    Text(note)
                        .font(.graphiteLabel(size: 16, relativeTo: .subheadline))
                        .foregroundStyle(GraphitePalette.graphite)
                        .accessibilityIdentifier("handwriting-lesson-note")
                }
                HStack {
                    Text("\(index + 1) of \(Self.prompts.count)")
                        .font(.graphiteLabel(size: 16, relativeTo: .subheadline))
                        .foregroundStyle(GraphitePalette.faint)
                    Spacer()
                    Button("Clear") { drawing = PKDrawing() }
                        .disabled(drawing.strokes.isEmpty || learning)
                    Button("Skip") { advance() }
                        .disabled(learning)
                    Button(index == Self.prompts.count - 1 ? "Done" : "Next") { Task { await learnLine() } }
                        .disabled(drawing.strokes.isEmpty || learning)
                        .accessibilityIdentifier("handwriting-lesson-next")
                }
                .font(.graphiteLabel(size: 18, relativeTo: .body))
                Spacer(minLength: 0)
            }
            .padding(24)
            .background(GraphitePalette.paper)
            .navigationTitle("Teach your handwriting")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
    }

    private func learnLine() async {
        let prompt = Self.prompts[index]
        let text = prompt.replacingOccurrences(of: " ", with: "")
        learning = true
        defer { learning = false }
        lessonLog.info("Lesson line \(index + 1): \(drawing.strokes.count) strokes for \(text.count) characters")
        let report = await store.teach(strokes: drawing.strokes, text: text, source: .lesson).value
        guard let report, !report.learned.isEmpty else {
            let reason = report?.lineRejection ?? "the strokes didn't split into \(text.count) characters"
            lessonLog.notice("Lesson line \(index + 1) taught nothing: \(reason, privacy: .public)")
            note = "Couldn't tell the characters apart. Try again with a bit more space between them."
            drawing = PKDrawing()
            return
        }
        learnedTotal += report.learned.count
        note = report.rejected.isEmpty
            ? "Learned \(report.learned.count) characters."
            : "Learned \(report.learned.count); \(report.rejected.count) looked off and were left out."
        advance()
    }

    private func advance() {
        drawing = PKDrawing()
        if index + 1 < Self.prompts.count {
            index += 1
        } else {
            lessonLog.info("Lesson finished: \(learnedTotal) characters learned this sitting")
            dismiss()
        }
    }
}

private struct LessonCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.drawingPolicy = .anyInput
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.overrideUserInterfaceStyle = .light
        canvas.tool = PKInkingTool(.pen, color: .black, width: 3)
        canvas.delegate = context.coordinator
        canvas.drawing = drawing
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        if canvas.drawing != drawing { canvas.drawing = drawing }
    }

    func makeCoordinator() -> Coordinator { Coordinator(drawing: $drawing) }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        let drawing: Binding<PKDrawing>
        init(drawing: Binding<PKDrawing>) { self.drawing = drawing }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) { drawing.wrappedValue = canvasView.drawing }
    }
}

// The hand Etch writes answers in: how much it has learned, a lesson to teach it, and a way to forget it.
// The lesson is presented by the sheet that holds this section: a sheet hung on a Form row doesn't reliably appear.
struct HandwritingSection: View {
    let store: HandwritingStore
    @Binding var lessonOpen: Bool
    @State private var known = 0
    @State private var confirmingReset = false

    var body: some View {
        Section {
            Button("Teach Etch My Handwriting", systemImage: "pencil.and.scribble") { lessonOpen = true }
                .accessibilityIdentifier("handwriting-teach")
            if known > 0 {
                Button("Forget My Handwriting", systemImage: "trash", role: .destructive) { confirmingReset = true }
                    .accessibilityIdentifier("handwriting-forget")
            }
        } header: {
            Text("Handwriting")
        } footer: {
            Text(known == 0
                 ? "Answers are written in Etch's own hand until it learns yours, from a short lesson or from math you keep."
                 : "Etch writes answers in your hand. It knows \(known) characters and keeps learning from math you keep.")
                .accessibilityIdentifier("handwriting-known")
        }
        .onAppear(perform: refresh)
        .onChange(of: lessonOpen) { if !lessonOpen { refresh() } }
        .confirmationDialog("Forget your handwriting?", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Forget", role: .destructive) {
                store.reset()
                refresh()
            }
        } message: {
            Text("Answers go back to Etch's own hand until it learns yours again.")
        }
    }

    private func refresh() {
        known = store.profile.glyphCount
    }
}
