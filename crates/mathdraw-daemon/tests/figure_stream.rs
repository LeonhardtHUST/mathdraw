//! Public subprocess regression tests. Never import the private worker implementation.
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::io::{BufRead, BufReader, Cursor, Read, Write};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use svgtypes::{
    SimplePathSegment::{self, LineTo, MoveTo},
    SimplifyingPathParser,
};

struct Worker {
    child: Child,
    input: Option<ChildStdin>,
    output: BufReader<ChildStdout>,
}
impl Worker {
    fn start() -> Self {
        let mut child = Command::new(env!("CARGO_BIN_EXE_mathdraw"))
            .arg("figure-stream")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        let input = child.stdin.take();
        let output = BufReader::new(child.stdout.take().unwrap());
        Self { child, input, output }
    }
    fn send(&mut self, control: Value, body: &[u8]) {
        let i = self.input.as_mut().unwrap();
        writeln!(i, "{control}").unwrap();
        i.write_all(body).unwrap();
        i.flush().unwrap();
    }
    fn reply(&mut self) -> Value {
        let mut line = String::new();
        self.output.read_line(&mut line).unwrap();
        serde_json::from_str(&line).unwrap()
    }
    fn call(&mut self, c: Value, b: &[u8]) -> Value {
        self.send(c, b);
        self.reply()
    }
    fn code(&mut self, s: &str) {
        let r = self.reply();
        assert_eq!(r["ok"], false, "{r}");
        assert_eq!(r["error"]["code"], s, "{r}");
        assert!(!self.child.wait().unwrap().success());
        let mut rest = vec![];
        self.output.read_to_end(&mut rest).unwrap();
        assert!(rest.is_empty());
    }
    fn begin(&mut self, f: &Value) {
        let r = self.call(json!({"op":"begin","figure":f}), &[]);
        assert_eq!(r["ok"], true, "{r}");
    }
}
impl Drop for Worker {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn hash(data: &[u8]) -> String {
    Sha256::digest(data).iter().map(|b| format!("{b:02x}")).collect()
}
fn bytes(rows: &[f64]) -> Vec<u8> {
    rows.iter().flat_map(|x| x.to_le_bytes()).collect()
}
fn f(kind: &str, fmt: &str, n: usize, b: &[u8]) -> Value {
    json!({"version":1,"kind":kind,"format":fmt,"rows":n,"sha256":hash(b),
        "xRange":[0.,1.],"yRange":[0.,1.],"xUnit":"s","yUnit":"V","sizePt":[176.,118.]})
}
fn output(w: &mut Worker, f: &Value, parts: &[&[u8]]) -> Vec<u8> {
    let begin = w.call(json!({"op":"begin","figure":f}), &[]);
    assert_eq!(begin["ok"], true, "{begin}");
    assert_eq!(begin["expectedBytes"], parts.iter().map(|x| x.len()).sum::<usize>());
    let mut received = 0;
    for (seq, b) in parts.iter().enumerate() {
        let ack = w.call(json!({"op":"chunk","seq":seq,"bytes":b.len()}), b);
        received += b.len();
        assert_eq!(ack, json!({"ok":true,"nextSeq":seq+1,"receivedBytes":received}));
    }
    let r = w.call(json!({"op":"finish"}), &[]);
    assert_eq!(r["ok"], true, "{r}");
    assert_eq!(r["figure"], *f);
    assert_eq!(r["inputSha256"], f["sha256"]);
    assert_eq!(r["rows"], f["rows"]);
    let mut b = vec![0; r["bytes"].as_u64().unwrap() as usize];
    w.output.read_exact(&mut b).unwrap();
    assert_eq!(r["sha256"], hash(&b));
    b
}

fn coordinates(xml: &roxmltree::Document<'_>) -> Vec<SimplePathSegment> {
    let line = xml.descendants().find(|n| n.attribute("stroke") == Some("#0a5e96")).unwrap();
    SimplifyingPathParser::from(line.attribute("d").unwrap()).collect::<Result<Vec<_>, _>>().unwrap()
}

#[test]
fn line_carries_exact_nonlinear_x_samples_across_chunk_boundary() {
    let mut w = Worker::start();
    let caps = w.call(json!({"op":"capabilities"}), &[]);
    assert_eq!(caps["version"], 1);
    assert_eq!(caps["encoding"], "f64le");
    assert_eq!(caps["limits"]["maxInFlight"], 1);
    let b = bytes(&[0., 0., 0.25, 1., 1., 0.25]);
    let f = f("polyline2d", "svg", 3, &b);
    let svg = output(&mut w, &f, &[&b[..16], &b[16..]]);
    assert_eq!(svg, output(&mut w, &f, &[&b]));
    let xml = roxmltree::Document::parse(std::str::from_utf8(&svg).unwrap()).unwrap();
    assert_eq!(coordinates(&xml), [MoveTo { x: 48., y: 84. }, LineTo { x: 76., y: 23. }, LineTo { x: 160., y: 68.75 }]);
    assert!(xml.descendants().any(|n| n.has_tag_name("use")), "native axis labels");
    drop(w.input.take());
    assert!(w.child.wait().unwrap().success());
}

#[test]
fn segments_keep_discontinuity_and_cancel_does_not_leak_state() {
    let b = bytes(&[0., 0., 0.25, 1., 0.5, 0.5, 1., 0.25]);
    let mut w = Worker::start();
    let fig = f("segments2d", "svg", 2, &b);
    w.begin(&fig);
    assert_eq!(w.call(json!({"op":"chunk","seq":0,"bytes":32}), &b[..32])["nextSeq"], 1);
    assert_eq!(w.call(json!({"op":"cancel"}), &[]), json!({"ok":true,"cancelled":true}));
    let svg = output(&mut w, &fig, &[&b]);
    let xml = roxmltree::Document::parse(std::str::from_utf8(&svg).unwrap()).unwrap();
    assert_eq!(
        coordinates(&xml),
        [
            MoveTo { x: 48., y: 84. },
            LineTo { x: 76., y: 23. },
            MoveTo { x: 104., y: 53.5 },
            LineTo { x: 160., y: 68.75 }
        ]
    );
}

#[test]
fn actual_pdf_and_svg_render_both_cell_extrema_and_legend() {
    let b = bytes(&[0., 0., 1., 0., 1., 1., 295., 0., 0., 0., 1., 1., 1., 310.]);
    let mut w = Worker::start();
    for fmt in ["pdf", "svg"] {
        let mut fig = f("triangles2d-scalar", fmt, 2, &b);
        fig["valueRange"] = json!([295., 310.]);
        fig["valueUnit"] = json!("K");
        let data = output(&mut w, &fig, &[&b]);
        if fmt == "pdf" {
            assert!(data.starts_with(b"%PDF-"));
            assert!(data.ends_with(b"%%EOF"));
            continue;
        }
        let xml = roxmltree::Document::parse(std::str::from_utf8(&data).unwrap()).unwrap();
        let paths: Vec<_> =
            xml.descendants().filter(|n| n.has_tag_name("path")).filter_map(|n| n.attribute("d")).collect();
        assert!(paths.iter().any(|d| d.contains("112") && d.ends_with('z')));
        assert!(paths.len() > 32, "legend and both cells must be present");
    }
}

#[test]
fn strict_descriptor_and_resource_limits() {
    let b = bytes(&[0., 0., 1., 1.]);
    for (k, v, code) in [
        ("version", json!(2), "VERSION"),
        ("xRange", json!([0., 0.]), "RANGE"),
        ("xRange", json!([-1e308, 1e308]), "RANGE"),
        ("xUnit", json!("<script>"), "UNIT"),
        ("rows", json!(1), "BUDGET"),
        ("rows", json!(100001), "BUDGET"),
        ("kind", json!("triangles2d-nodal"), "CONTROL_SCHEMA"),
        ("sizePt", json!([10., 100.]), "SIZE"),
        ("format", json!("html"), "CONTROL_SCHEMA"),
        ("valueUnit", json!("K"), "VALUE_SCALE"),
        ("valueRange", Value::Null, "CONTROL_SCHEMA"),
        ("path", json!("no-file"), "CONTROL_SCHEMA"),
        ("sha256", json!("xx"), "DIGEST"),
    ] {
        let mut fig = f("polyline2d", "svg", 2, &b);
        fig[k] = v;
        let mut w = Worker::start();
        w.send(json!({"op":"begin","figure":fig}), &[]);
        w.code(code);
    }
}

#[test]
fn invalid_row_bytes_or_hash_cannot_produce_an_artifact() {
    let good = bytes(&[0., 0., 1., 1.]);
    let base = f("polyline2d", "svg", 2, &good);
    for (seq, n, code) in [
        (1, 32, "SEQUENCE"),
        (0, 17, "CHUNK_SIZE"),
        (0, 0, "CHUNK_SIZE"),
        (0, 262145, "CHUNK_SIZE"),
        (0, 48, "CHUNK_SIZE"),
    ] {
        let mut w = Worker::start();
        w.begin(&base);
        w.send(json!({"op":"chunk","seq":seq,"bytes":n}), &[]);
        w.code(code);
    }
    for (v, code) in [(f64::NAN, "NONFINITE"), (f64::INFINITY, "NONFINITE"), (-0.1, "OUT_OF_RANGE")] {
        let mut w = Worker::start();
        w.begin(&base);
        w.send(json!({"op":"chunk","seq":0,"bytes":32}), &bytes(&[0., v, 1., 1.]));
        w.code(code);
    }
    let mut w = Worker::start();
    w.begin(&base);
    assert_eq!(w.call(json!({"op":"chunk","seq":0,"bytes":32}), &bytes(&[0., 0., 1., 0.]))["ok"], true);
    w.send(json!({"op":"finish"}), &[]);
    w.code("HASH_MISMATCH");
}

#[test]
fn truncated_frames_and_confused_states_fail_closed() {
    let base = f("polyline2d", "svg", 2, &[0; 32]);
    for (raw, code) in [
        (r#"{"op":"finish"}"#, "NO_TASK"),
        (r#"{"op":"capabilities","more":true}"#, "CONTROL_SCHEMA"),
        (r#"{"op":"cancel","op":"capabilities"}"#, "CONTROL_SCHEMA"),
    ] {
        let mut w = Worker::start();
        writeln!(w.input.as_mut().unwrap(), "{raw}").unwrap();
        w.code(code);
    }
    let mut w = Worker::start();
    w.begin(&base);
    w.send(json!({"op":"finish"}), &[]);
    w.code("INCOMPLETE");
    let mut w = Worker::start();
    w.begin(&base);
    w.send(json!({"op":"begin","figure":base}), &[]);
    w.code("BUSY");
    let mut w = Worker::start();
    w.begin(&base);
    drop(w.input.take());
    w.code("TRUNCATED_TASK");
    let mut w = Worker::start();
    w.begin(&base);
    w.send(json!({"op":"chunk","seq":0,"bytes":32}), &[0; 1]);
    drop(w.input.take());
    w.code("TRUNCATED_CHUNK");
    let mut w = Worker::start();
    let mut too_long = Cursor::new(vec![b' '; 8193]);
    std::io::copy(&mut too_long, w.input.as_mut().unwrap()).unwrap();
    w.code("CONTROL_FRAME");
}

#[test]
fn degenerate_cells_and_nodal_reinterpretation_are_rejected() {
    let b = bytes(&[0., 0., 0.5, 0.5, 1., 1., 1.]);
    let mut fig = f("triangles2d-scalar", "svg", 1, &b);
    let mut w = Worker::start();
    w.send(json!({"op":"begin","figure":fig}), &[]);
    w.code("VALUE_SCALE");
    fig["valueRange"] = json!([0., 2.]);
    fig["valueUnit"] = json!("K");
    let mut w = Worker::start();
    w.begin(&fig);
    w.send(json!({"op":"chunk","seq":0,"bytes":56}), &b);
    w.code("DEGENERATE");
    let mut w = Worker::start();
    w.begin(&fig);
    w.send(json!({"op":"chunk","seq":0,"bytes":72}), &[]);
    w.code("CHUNK_SIZE");
}

#[test]
fn exact_ngspice_binary64_range_survives_json_control_roundtrip() {
    // This decimal is one ULP below what serde_json's default fast parser returns.
    let y = 3.930_101_628_371_849_3_f64;
    let x = 0.000_600_000_000_000_000_1_f64;
    let b = bytes(&[0.0, 0.0, x, y]);
    let mut fig = f("polyline2d", "svg", 2, &b);
    fig["xRange"] = json!([0., x]);
    fig["yRange"] = json!([0., y]);
    // Independent literal output check: parsing both sides using the same fast parser would mask drift.
    let mut w = Worker::start();
    w.begin(&fig);
    assert_eq!(w.call(json!({"op":"chunk","seq":0,"bytes":32}), &b)["ok"], true);
    w.send(json!({"op":"finish"}), &[]);
    let mut line = String::new();
    w.output.read_line(&mut line).unwrap();
    assert!(line.contains("\"yRange\":[0.0,3.9301016283718493]"), "{line}");
    assert!(line.contains("\"xRange\":[0.0,0.0006000000000000001]"), "{line}");
}

#[test]
fn malformed_but_in_budget_control_cannot_expand_the_error_frame() {
    let s = "x".repeat(8140);
    let mut w = Worker::start();
    w.send(json!({"op":s}), &[]);
    let mut line = String::new();
    w.output.read_line(&mut line).unwrap();
    assert!(line.len() <= 8192 && !line.contains(&s));
    assert_eq!(serde_json::from_str::<Value>(&line).unwrap()["error"]["code"], "CONTROL_SCHEMA");
    assert!(!w.child.wait().unwrap().success());
}
