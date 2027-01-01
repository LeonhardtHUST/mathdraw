# Picture / Lab starter

Extract this source kit into a writable directory. It includes matching Core, Plain and Lab sources, the runner, and the README saddle figure. Install the runtime archive from the **same SHA256SUMS** first. This is not a system-wide Cabal installation.

Install GHC, Cabal and the Haskell `network` package locally. Put the installed `mathdraw` CLI on PATH (or set `MATHDRAW_DAEMON` to its sibling daemon binary). If you set `MATHDRAW_SOCKET`, it must point to a running matching daemon. Use qpdf 11+ for PDF validation.

```sh
export PATH="$HOME/.local/bin:$PATH"
lab/scripts/mathdraw-lab saddle_xy.hs -o saddle.svg
# Both PDF and SVG (requires qpdf):
lab/scripts/mathdraw-lab saddle_xy.hs --both -o saddle.pdf
```

In a checkout the same runner prefers `MATHDRAW_DAEMON`, then the local release daemon, then the installed CLI on PATH when starting a private daemon.

To inspect a finished output and record its digest without modifying it, see [artifact checks](docs/dev/AGENT_ARTIFACTS.md).
