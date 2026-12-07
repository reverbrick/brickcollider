//! Minimal OSC message encoder (int32, float32, string).
pub enum Arg<'a> { I(i32), F(f32), S(&'a str), B(&'a [u8]) }

fn pad(buf: &mut Vec<u8>, s: &str) {
    buf.extend_from_slice(s.as_bytes());
    buf.push(0);
    while buf.len() % 4 != 0 { buf.push(0); }
}

pub fn msg(addr: &str, args: &[Arg]) -> Vec<u8> {
    let mut b = Vec::with_capacity(64);
    pad(&mut b, addr);
    let tags: String = std::iter::once(',')
        .chain(args.iter().map(|a| match a { Arg::I(_) => 'i', Arg::F(_) => 'f', Arg::S(_) => 's', Arg::B(_) => 'b' }))
        .collect();
    pad(&mut b, &tags);
    for a in args {
        match a {
            Arg::I(v) => b.extend_from_slice(&v.to_be_bytes()),
            Arg::F(v) => b.extend_from_slice(&v.to_be_bytes()),
            Arg::S(s) => pad(&mut b, s),
            Arg::B(d) => {
                b.extend_from_slice(&(d.len() as i32).to_be_bytes());
                b.extend_from_slice(d);
                while b.len() % 4 != 0 { b.push(0); }
            }
        }
    }
    b
}

/// Bundle executed immediately (timetag 1).
pub fn bundle(msgs: &[Vec<u8>]) -> Vec<u8> {
    let mut b = b"#bundle\0".to_vec();
    b.extend_from_slice(&1u64.to_be_bytes());
    for m in msgs { b.extend_from_slice(&(m.len() as i32).to_be_bytes()); b.extend_from_slice(m); }
    b
}

/// A `/fail` reply from scsynth for command `cmd` (e.g. "/n_query").
pub fn is_fail(msg: &[u8], cmd: &str) -> bool {
    msg.starts_with(b"/fail\0") && msg.windows(cmd.len() + 1).any(|w| &w[..cmd.len()] == cmd.as_bytes() && w[cmd.len()] == 0)
}

/// If `msg` is an OSC message to `addr`, all its arguments as floats (f or i).
pub fn parse_floats(msg: &[u8], addr: &str) -> Option<Vec<f32>> {
    let str_end = |from: usize| msg.get(from..)?.iter().position(|&b| b == 0).map(|p| from + p);
    let a_end = str_end(0)?;
    if &msg[..a_end] != addr.as_bytes() { return None; }
    let t0 = (a_end + 4) & !3;
    let t_end = str_end(t0)?;
    let tags = msg.get(t0..t_end)?;
    if tags.first() != Some(&b',') { return None; }
    let mut p = (t_end + 4) & !3;
    let mut out = Vec::with_capacity(tags.len());
    for &t in &tags[1..] {
        let w: [u8; 4] = msg.get(p..p + 4)?.try_into().ok()?;
        match t { b'f' => out.push(f32::from_be_bytes(w)), b'i' => out.push(i32::from_be_bytes(w) as f32), _ => return None }
        p += 4;
    }
    Some(out)
}

/// If `msg` is an OSC message to `addr`, its last argument as a float (f or i).
#[allow(dead_code)]
pub fn parse_last_float(msg: &[u8], addr: &str) -> Option<f32> {
    let str_end = |from: usize| msg.get(from..)?.iter().position(|&b| b == 0).map(|p| from + p);
    let a_end = str_end(0)?;
    if &msg[..a_end] != addr.as_bytes() { return None; }
    let t0 = (a_end + 4) & !3;
    let t_end = str_end(t0)?;
    let tags = msg.get(t0..t_end)?;
    if tags.first() != Some(&b',') { return None; }
    let mut p = (t_end + 4) & !3;
    let mut last = None;
    for &t in &tags[1..] {
        let w: [u8; 4] = msg.get(p..p + 4)?.try_into().ok()?;
        match t { b'f' => last = Some(f32::from_be_bytes(w)), b'i' => last = Some(i32::from_be_bytes(w) as f32), _ => return None }
        p += 4;
    }
    last
}

#[cfg(test)]
mod fail_tests {
    #[test] fn fail_reply() {
        let m = super::msg("/fail", &[super::Arg::S("/n_query"), super::Arg::S("Node 3000 not found")]);
        assert!(super::is_fail(&m, "/n_query"));
        assert!(!super::is_fail(&m, "/n_set"));
        assert!(!super::is_fail(&super::msg("/n_info", &[super::Arg::I(3000)]), "/n_query"));
    }
}

#[cfg(test)]
mod tests {
    #[test] fn encoding() {
        let m = super::msg("/n_set", &[super::Arg::I(3000), super::Arg::S("filter"), super::Arg::F(0.5)]);
        assert_eq!(&m[..8], b"/n_set\0\0"); assert_eq!(&m[8..12], b",isf"); assert_eq!(m.len(), 32); // 8 addr + 8 tags + 4 + 8 "filter" + 4
    }
    #[test] fn parse_reply() {
        let m = super::msg("/step", &[super::Arg::I(3001), super::Arg::I(-1), super::Arg::F(7.0)]);
        assert_eq!(super::parse_last_float(&m, "/step"), Some(7.0));
        assert_eq!(super::parse_last_float(&m, "/stop"), None);
        assert_eq!(super::parse_last_float(b"/step", "/step"), None);
        assert_eq!(super::parse_floats(&m, "/step"), Some(vec![3001.0, -1.0, 7.0]));
    }
    #[test] fn blob_and_bundle() {
        let m = super::msg("/x", &[super::Arg::B(&[1, 2, 3])]);
        assert_eq!(m, b"/x\0\0,b\0\0\0\0\0\x03\x01\x02\x03\0");
        let b = super::bundle(&[m.clone()]);
        assert_eq!(&b[..8], b"#bundle\0"); assert_eq!(b.len(), 16 + 4 + m.len());
    }
}
