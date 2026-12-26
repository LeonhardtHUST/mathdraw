//! Iterative Tarjan traversal. Components occupy contiguous ranges, sinks first.
//! Recursion depth never depends on the number of overlapping faces.
use super::face_pool::Node;
use super::{RenderError, Workspace};

const UNSEEN: usize = usize::MAX;

pub(super) struct Components {
    pub order: Vec<usize>,
    pub start: Vec<usize>,
}

impl Components {
    pub fn ranges(&self) -> impl Iterator<Item = &[usize]> {
        self.order.chunk_by(|a, b| self.start[*a] == self.start[*b])
    }
}

struct Visit {
    index: usize,
    low: usize,
    next: usize,
}

struct Traversal {
    visits: Vec<Visit>,
    pending: Vec<usize>,
    path: Vec<usize>,
    output: Components,
}

impl Traversal {
    fn enter(&mut self, v: usize) {
        let index = self.pending.len() + self.output.order.len();
        self.visits[v] = Visit { index, low: index, next: 0 };
        self.pending.push(v);
        self.path.push(v);
    }

    fn exit(&mut self, v: usize) {
        self.path.pop();
        if let Some(&parent) = self.path.last() {
            self.visits[parent].low = self.visits[parent].low.min(self.visits[v].low);
        }
        if self.visits[v].index != self.visits[v].low {
            return;
        }
        let start = self.output.order.len();
        while let Some(i) = self.pending.pop() {
            self.output.start[i] = start;
            self.output.order.push(i);
            if i == v {
                break;
            }
        }
    }

    fn traverse(&mut self, nodes: &[Node], root: usize) {
        self.enter(root);
        while let Some(&v) = self.path.last() {
            let n = &nodes[v];
            let k = self.visits[v].next;
            let Some(to) = n.nearer.get(k).copied().or_else(|| n.peer.filter(|_| k == n.nearer.len())) else {
                self.exit(v);
                continue;
            };
            self.visits[v].next += 1;
            // Opaque matter fits between transparency passes. A surface in
            // front of the glass bounds its slot, never splits the glass.
            if n.glass && !nodes[to].glass {
                continue;
            }
            if self.visits[to].index == UNSEEN {
                self.enter(to);
            } else if self.output.start[to] == UNSEEN {
                self.visits[v].low = self.visits[v].low.min(self.visits[to].index);
            }
        }
    }
}

pub(super) fn components(nodes: &[Node], work: &Workspace) -> Result<Components, RenderError> {
    let n = nodes.len();
    let stage = "depth components";
    let mut walk = Traversal {
        visits: work.vec(stage, n)?,
        pending: work.vec(stage, n)?,
        path: work.vec(stage, n)?,
        output: Components { order: work.vec(stage, n)?, start: work.vec(stage, n)? },
    };
    walk.visits.resize_with(n, || Visit { index: UNSEEN, low: UNSEEN, next: 0 });
    walk.output.start.resize(n, UNSEEN);
    for i in 0..n {
        if walk.visits[i].index == UNSEEN {
            walk.traverse(nodes, i);
        }
    }
    work.release(walk.pending);
    work.release(walk.path);
    work.release(walk.visits);
    Ok(walk.output)
}
