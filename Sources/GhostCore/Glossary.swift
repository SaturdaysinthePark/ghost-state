import Foundation

/// Two-sentence explanations of the terms Ghost State's screens use, for people new to local
/// models (UX W2, O3). One place, so every screen says the same thing.
public enum Glossary {
    public enum Term: String, CaseIterable, Sendable {
        case gguf, mlx, quantization, context, engine, router, wired, compressed, pressure, swap

        public var title: String {
            switch self {
            case .gguf: "GGUF"
            case .mlx: "MLX"
            case .quantization: "Quantization"
            case .context: "Context"
            case .engine: "Engine"
            case .router: "Router"
            case .wired: "macOS (wired)"
            case .compressed: "Compressed"
            case .pressure: "Memory pressure"
            case .swap: "Swap"
            }
        }

        public var explanation: String {
            switch self {
            case .gguf:
                "A single-file model format used by llama.cpp, LM Studio and Ollama. One file holds the whole model, already shrunk to a size."
            case .mlx:
                "Apple's own framework for running models on Apple Silicon. MLX models are folders, and are often a little faster on a Mac."
            case .quantization:
                "How much a model has been shrunk, by storing each weight in fewer bits. Smaller downloads load faster and fit in less memory; larger ones answer a little better."
            case .context:
                "How much text the model can keep in mind at once: your prompt, the files a tool sends, and the answer so far. More context needs more memory."
            case .engine:
                "The program that actually runs a model, such as llama.cpp, MLX or Ollama. Ghost State starts and stops engines for you and picks one that can read the model."
            case .router:
                "One address on this Mac that your tools send requests to. It starts the model a request names, on the right engine, and passes the answer back."
            case .wired:
                "Memory macOS keeps for itself and for running models' weights. It can't be compressed or moved to disk, so it is the part that never gives way."
            case .compressed:
                "App memory macOS has squeezed to make room, instead of moving it to disk. It is a sign memory is in demand, but not yet a problem."
            case .pressure:
                "macOS's own measure of how hard it is working to find memory: normal, warning or critical. At warning, models and apps start to slow down."
            case .swap:
                "Memory macOS has moved to disk because RAM ran out. A little is normal; a lot makes switching apps and a model's answers slow."
            }
        }
    }
}
