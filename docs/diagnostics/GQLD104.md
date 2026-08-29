# GQLD104: Ruby parse failed

- Cause: Prism could not parse a selected Ruby file.
- Runtime impact: declarations in that file are skipped.
- Fix: correct the reported Ruby syntax or exclude unsupported generated input.
- False positives: version-specific syntax requires a compatible Prism version.
- Suppression: fix or exclude the file; hiding parse failures is discouraged.
