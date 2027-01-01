# Agent-facing publication artifact inspection

`lab/scripts/inspect_artifact.py` is a deliberately small, read-only local CLI.
It does not compile Haskell, start a daemon, open the GUI, fetch network
resources, or run arbitrary commands. Use it after the trusted author or renderer
provides an artifact and its expected byte identity.

```sh
python3 lab/scripts/inspect_artifact.py figure.svg --sha256 EXPECTED_ARTIFACT_SHA256 \
  --source Figure.hs EXPECTED_SOURCE_SHA256
```

For PDF, install qpdf as required by the Lab publication gate. For SVG, a
well-formed SVG document in the SVG namespace is required. The command returns
one compact JSON document and exits nonzero with `HOLD` on any missing,
unsupported, stale, changing or structurally invalid file. The caller must
supply the frozen expected SHA-256 values, rather than silently replacing
them with newly observed values whenever a check fails.

`STRUCTURE_VALID` verifies the expected byte identity and performs the same
structural publication checks used by the existing Lab staging gate. Each
optional `--source PATH SHA256` separately verifies the explicitly declared
source bytes. The flags `renderSourceRelationshipVerified`,
`mathCorrectnessVerified` and `visualQualityVerified` are **always false**:
this local check cannot prove that an artifact was rendered from the supplied
source, that the geometry is scientifically correct, or that the figure meets
its visual and semantic requirements. It is not an authorization or release
decision. The [local MCP server](../../scripts/mathdraw_mcp/README.md) also
provides `mathdraw_artifact_verify` for artifacts from its own session. That
tool compares byte identity; it does **not** perform this structural check. No source path is required for structural-only review.

An Agent should call the inspection tool against its frozen expected
artifact ID, then surface the remaining semantic/visual checks to the
appropriate validator rather than treating this receipt as a mathematical
certificate. For numeric input, the [figure stream](FIGURE_STREAM.md) returns
a digest of the submitted rows and a digest of the output. The latter is a
suitable expected artifact ID for this inspector. Neither digest certifies
scientific correctness. See [the repair plan](REPAIR_PLAN.md) for the wider
scope of numerical evidence.

Run `python3 -B lab/scripts/check_artifact_inspection.py` from the repository root
to verify success, stale source/figure, invalid SVG with matching digest and
mid-inspection file modification. The actual rendering path is independently
tested by the Lab and native rendering suites.

A successful trusted Lab publication can emit its own receipt with
`mathdraw-lab Figure.hs --both --receipt`. Use the emitted artifact
SHA-256 as the inspector's expected identity. That receipt binds the
tracked entry file (or watched Haskell dependencies) to the publication
attempt, but is not a hermetic source proof for fonts, imported bitmaps,
external data or all transitively consumed files. Failed/stale renders
emit no success receipt.
