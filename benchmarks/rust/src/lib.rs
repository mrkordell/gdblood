use godot::classes::{INode, MultiMesh, Node};
use godot::prelude::*;

const CHECKSUM_MOD: i64 = 1_000_000_007;

struct RustBenchExtension;

#[gdextension]
unsafe impl ExtensionLibrary for RustBenchExtension {}

/// Pure Rust deterministic 2D fixed-point entity + 32x32 spatial-grid simulation.
pub fn simulate_entities(entity_count: i64, steps: i64) -> i64 {
    let n = entity_count as usize;
    let mut px = Vec::with_capacity(n);
    let mut py = Vec::with_capacity(n);
    let mut vx = Vec::with_capacity(n);
    let mut vy = Vec::with_capacity(n);
    let mut seed: i64 = 1234567;
    for _ in 0..n {
        seed = (seed * 1103515245 + 12345) % 2_147_483_647;
        px.push(seed % 65536);
        seed = (seed * 1103515245 + 12345) % 2_147_483_647;
        py.push(seed % 65536);
        seed = (seed * 1103515245 + 12345) % 2_147_483_647;
        vx.push((seed % 513) - 256);
        seed = (seed * 1103515245 + 12345) % 2_147_483_647;
        vy.push((seed % 513) - 256);
    }

    let mut cells = vec![0i64; 1024];
    let mut checksum: i64 = 0;
    for _ in 0..(steps as usize) {
        cells.fill(0);
        for i in 0..n {
            let mut nvx = vx[i] - (vx[i] / 64);
            let mut nvy = vy[i] - 12 - (vy[i] / 64);
            let mut nx = px[i] + nvx;
            let mut ny = py[i] + nvy;
            if nx < 0 {
                nx = -nx;
                nvx = -nvx;
            } else if nx >= 65536 {
                nx = 131071 - nx;
                nvx = -nvx;
            }
            if ny < 0 {
                ny = -ny;
                nvy = -nvy;
            } else if ny >= 65536 {
                ny = 131071 - ny;
                nvy = -nvy;
            }
            px[i] = nx;
            py[i] = ny;
            vx[i] = nvx;
            vy[i] = nvy;
            let gx = (nx / 2048) as usize;
            let gy = (ny / 2048) as usize;
            cells[gy * 32 + gx] += 1;
        }
        let mut step_sum: i64 = 0;
        for (c, &count) in cells.iter().enumerate() {
            if count > 0 {
                step_sum = (step_sum + count * (c as i64 + 1)) % CHECKSUM_MOD;
            }
        }
        checksum = (checksum * 31 + step_sum) % CHECKSUM_MOD;
    }
    checksum
}

/// Child node owning mutable state accessed via gdext's standard `bind_mut()` / `bind()` guards.
#[derive(GodotClass)]
#[class(base = Node, init)]
struct RustStateNode {
    base: Base<Node>,
    counter: i64,
    #[init(val = 1000)]
    energy: i64,
    checksum: i64,
}

impl RustStateNode {
    fn reset_state(&mut self) {
        self.counter = 0;
        self.energy = 1000;
        self.checksum = 0;
    }

    fn edit_step(&mut self, i: i64) {
        self.counter += 1;
        self.energy = (self.energy * 3 + i) % CHECKSUM_MOD;
        self.checksum = (self.checksum + self.counter + self.energy) % CHECKSUM_MOD;
    }
}

/// Child node receiving `RustBenchRunner::pulse` signals via idiomatic gdext `connect_other`.
#[derive(GodotClass)]
#[class(base = Node, init)]
struct RustSignalReceiver {
    base: Base<Node>,
    signal_count: i64,
    signal_sum: i64,
}

#[godot_api]
impl RustSignalReceiver {
    #[func]
    fn on_pulse(&mut self, seq: i64, payload: i64) {
        self.signal_count += 1;
        self.signal_sum = (self.signal_sum + seq * 7 + payload) % CHECKSUM_MOD;
    }
}

/// Main Rust gdext benchmark host node.
#[derive(GodotClass)]
#[class(base = Node, init)]
struct RustBenchRunner {
    base: Base<Node>,
    state_node: Option<Gd<RustStateNode>>,
    receiver: Option<Gd<RustSignalReceiver>>,
    signals_connected: bool,
}

#[godot_api]
impl RustBenchRunner {
    #[signal]
    fn pulse(seq: i64, payload: i64);

    /// Workload 1: Pure rules / deterministic 2D simulation loop.
    #[func]
    fn run_pure_sim(&self, entities: i64, steps: i64) -> i64 {
        simulate_entities(entities, steps)
    }

    /// Workload 3: Paired `bind_mut()` + `bind()` state mutation and readback cycles on a Godot Node.
    #[func]
    fn run_state_edit_read(&mut self, iterations: i64) -> i64 {
        if self.state_node.is_none() {
            let child = RustStateNode::new_alloc();
            self.base_mut().add_child(&child);
            self.state_node = Some(child);
        }
        let target = self.state_node.as_mut().unwrap();
        target.bind_mut().reset_state();
        let mut total: i64 = 0;
        for i in 0..iterations {
            target.bind_mut().edit_step(i);
            let snap = target.bind().checksum;
            total = (total + snap) % CHECKSUM_MOD;
        }
        total
    }

    #[func]
    fn prepare_signals(&mut self) {
        if self.signals_connected {
            return;
        }
        let recv = RustSignalReceiver::new_alloc();
        self.base_mut().add_child(&recv);
        self.signals().pulse().connect_other(&recv, RustSignalReceiver::on_pulse);
        self.receiver = Some(recv);
        self.signals_connected = true;
    }

    /// Workload 4: Emit `count` typed Godot signals and accumulate payloads in the handler.
    #[func]
    fn run_signal_storm(&mut self, count: i64) -> i64 {
        {
            let recv = self.receiver.as_mut().expect("prepare_signals must run first");
            let mut r = recv.bind_mut();
            r.signal_count = 0;
            r.signal_sum = 0;
        }
        for i in 0..count {
            let payload = (i * 13 + 5) % 10000;
            self.signals().pulse().emit(i, payload);
        }
        let recv = self.receiver.as_ref().unwrap();
        let r = recv.bind();
        if r.signal_count != count {
            return -1;
        }
        r.signal_sum
    }

    /// Workload 5: Fill an `instances * 12` 3D transform buffer in-place via `PackedFloat32Array::as_mut_slice`
    /// and upload via `MultiMesh::set_buffer`.
    #[func]
    fn run_packed_upload(&self, mut mesh: Gd<MultiMesh>, instances: i64, frames: i64) -> i64 {
        let n = instances as usize;
        let mut buf = PackedFloat32Array::new();
        buf.resize(n * 12);
        {
            let slice = buf.as_mut_slice();
            slice.fill(0.0);
            for i in 0..n {
                let b = i * 12;
                slice[b] = 1.0;
                slice[b + 5] = 1.0;
                slice[b + 10] = 1.0;
            }
        }
        for f in 0..frames {
            {
                let slice = buf.as_mut_slice();
                for i in 0..n {
                    let b = i * 12;
                    let ii = i as i64;
                    slice[b + 3] = ((ii + f) % 256) as f32;
                    slice[b + 7] = ((ii * 3 + f) % 256) as f32;
                    slice[b + 11] = ((ii * 7 + f) % 256) as f32;
                }
            }
            mesh.set_buffer(&buf);
        }
        mesh.get_instance_count() as i64
    }
}

/// Workload 2: Node subclass whose `process(delta)` is driven directly by Godot's SceneTree.
#[derive(GodotClass)]
#[class(base = Node, init)]
struct RustTickNode {
    base: Base<Node>,
    ticks: i64,
    acc: i64,
    #[init(val = 1)]
    step_size: i64,
}

#[godot_api]
impl INode for RustTickNode {
    fn process(&mut self, delta: f64) {
        let bump: i64 = if delta >= 0.0 { 1 } else { 0 };
        self.ticks += bump;
        self.acc = (self.acc + self.step_size * self.ticks) % CHECKSUM_MOD;
    }
}

#[godot_api]
impl RustTickNode {
    #[func]
    fn configure(&mut self, step_size: i64) {
        self.ticks = 0;
        self.acc = 0;
        self.step_size = step_size;
    }

    #[func]
    fn read_ticks(&self) -> i64 {
        self.ticks
    }

    #[func]
    fn read_acc(&self) -> i64 {
        self.acc
    }
}
