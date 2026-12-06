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

#[cfg(test)]
mod tests {
    #[test] fn encoding() {
        let m = super::msg("/n_set", &[super::Arg::I(3000), super::Arg::S("filter"), super::Arg::F(0.5)]);
        assert_eq!(&m[..8], b"/n_set\0\0"); assert_eq!(&m[8..12], b",isf"); assert_eq!(m.len(), 32); // 8 addr + 8 tags + 4 + 8 "filter" + 4
    }
    #[test] fn blob_and_bundle() {
        let m = super::msg("/x", &[super::Arg::B(&[1, 2, 3])]);
        assert_eq!(m, b"/x\0\0,b\0\0\0\0\0\x03\x01\x02\x03\0");
        let b = super::bundle(&[m.clone()]);
        assert_eq!(&b[..8], b"#bundle\0"); assert_eq!(b.len(), 16 + 4 + m.len());
    }
}
