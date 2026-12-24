// ONNX Runtime for macOS reads this once when the native library initializes.
// Always set it before the first ONNX import, including during local tests.
process.env.ORT_DISABLE_TELEMETRY = "1";
