//! A local, versioned figure subprocess. The Unix socket's frozen v14 ABI is unchanged.
mod axes;
mod drawing;
mod nodal;
mod spec;

use drawing::Drawing;
use serde::Serialize;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use spec::{capabilities, data_err, Command, Figure, MAX_CHUNK, MAX_CONTROL};
use std::io::{self, BufRead, Read, Write};
use std::process::ExitCode;

#[derive(Debug, Serialize)]
struct ErrInfo {
    code: &'static str,
    message: String,
}
type Result<T> = std::result::Result<T, ErrInfo>;
fn err<T>(code: &'static str, message: &str) -> Result<T> {
    Err(data_err(code, message))
}
fn hex(bytes: &[u8]) -> String {
    use std::fmt::Write;
    bytes.iter().fold(String::with_capacity(bytes.len() * 2), |mut text, b| {
        write!(&mut text, "{b:02x}").expect("String writes cannot fail");
        text
    })
}

fn io_err(e: io::Error) -> ErrInfo {
    data_err("IO", e)
}

struct Task {
    figure: Figure,
    drawing: Drawing,
    hash: Sha256,
    received: usize,
    seq: usize,
}

impl Task {
    fn new(figure: Figure) -> Result<Self> {
        figure.validate()?;
        Ok(Self { figure, drawing: Drawing::default(), hash: Sha256::new(), received: 0, seq: 0 })
    }
    fn expected(&self) -> usize {
        self.figure.rows * self.figure.row_bytes()
    }

    fn chunk(&mut self, reader: &mut impl Read, seq: usize, bytes: usize) -> Result<Value> {
        if seq != self.seq {
            return err("SEQUENCE", "chunk sequence mismatch");
        }
        if !(1..=MAX_CHUNK).contains(&bytes)
            || !bytes.is_multiple_of(self.figure.row_bytes())
            || bytes > self.expected() - self.received
        {
            return err("CHUNK_SIZE", "chunk must contain whole rows within remaining byte and frame limits");
        }
        let mut block = vec![0; bytes];
        reader.read_exact(&mut block).map_err(|e| data_err("TRUNCATED_CHUNK", e))?;
        self.hash.update(&block);
        for row in block.chunks_exact(self.figure.row_bytes()) {
            self.drawing.add(row, &self.figure)?;
        }
        self.received += bytes;
        self.seq += 1;
        Ok(json!({"ok":true,"nextSeq":self.seq,"receivedBytes":self.received}))
    }

    fn finish(self) -> Result<(Value, Vec<u8>)> {
        if self.received != self.expected() {
            return err("INCOMPLETE", "not all declared rows were received");
        }
        let digest = hex(&self.hash.finalize());
        if digest != self.figure.sha256 {
            return err("HASH_MISMATCH", "input does not match declared SHA-256");
        }
        let bytes = self.drawing.export(&self.figure)?;
        let receipt = json!({"ok":true,"mediaType":self.figure.format.media_type(),"bytes":bytes.len(),
            "sha256":hex(&Sha256::digest(&bytes)),"rows":self.figure.rows,"inputSha256":digest,"figure":self.figure});
        Ok((receipt, bytes))
    }
}

fn header(reader: &mut impl BufRead) -> Result<Option<Command>> {
    let mut line = Vec::new();
    let count = reader.take((MAX_CONTROL + 1) as u64).read_until(b'\n', &mut line).map_err(io_err)?;
    if count == 0 {
        return Ok(None);
    }
    if count > MAX_CONTROL || line.last() != Some(&b'\n') {
        return err("CONTROL_FRAME", "control must terminate with LF within the control byte limit");
    }
    serde_json::from_slice(&line).map(Some).map_err(|e| {
        // Keep externally supplied field/tag text out of diagnostics.
        data_err("CONTROL_SCHEMA", format!("invalid control or descriptor at line {}, column {}", e.line(), e.column()))
    })
}

fn run(reader: &mut impl BufRead, writer: &mut impl Write) -> Result<()> {
    let mut active = None::<Task>;
    while let Some(cmd) = header(reader)? {
        let (response, artifact) = match cmd {
            Command::Capabilities {} => (capabilities(), vec![]),
            Command::Begin { figure } => {
                if active.is_some() {
                    return err("BUSY", "one active figure is allowed");
                }
                let task = Task::new(figure)?;
                let ready =
                    json!({"ok":true,"nextSeq":0,"rowBytes":task.figure.row_bytes(),"expectedBytes":task.expected()});
                active = Some(task);
                (ready, vec![])
            }
            Command::Chunk { seq, bytes } => {
                let task = active.as_mut().ok_or_else(|| data_err("NO_TASK", "begin before chunk"))?;
                (task.chunk(reader, seq, bytes)?, vec![])
            }
            Command::Finish {} => active.take().ok_or_else(|| data_err("NO_TASK", "begin before finish"))?.finish()?,
            Command::Cancel {} => {
                active.take().ok_or_else(|| data_err("NO_TASK", "no active task to cancel"))?;
                (json!({"ok":true,"cancelled":true}), vec![])
            }
        };
        writeln!(writer, "{response}")
            .and_then(|_| writer.write_all(&artifact))
            .and_then(|_| writer.flush())
            .map_err(io_err)?;
    }
    if active.is_some() {
        return err("TRUNCATED_TASK", "EOF before finish or cancel");
    }
    Ok(())
}

pub(super) fn entry() -> ExitCode {
    let mut out = io::BufWriter::new(io::stdout().lock());
    if let Err(e) = run(&mut io::stdin().lock(), &mut out) {
        let _ = writeln!(out, "{}", json!({"ok":false,"error":e}));
        let _ = out.flush();
        return ExitCode::from(2);
    }
    ExitCode::SUCCESS
}
