//! Class: OPC DA synchronous edits shared by all sidecar clients, outside the Host and MMF.
//! Inv: reads and callbacks see the same value until the next capture generation, including
//! unchanged source bytes. Tests cover retained frames, quality, type checks and restoration.
//! N+1: every DA read path uses Mirror::sample. Bus scalar conversions stay in windows.rs.
use icem_bus::Value;
use icem_opc_da_codec::{Frame, Received, Sample};
use std::{collections::BTreeMap, time::Instant};

pub(crate) struct Mirror {
    pub(crate) source: Received,
    // At most one edit per validated address in the captured geometry.
    edits: BTreeMap<u16, (Value, u64)>,
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum WriteError {
    UnknownItem,
    BadType,
}

impl Mirror {
    pub(crate) fn new(frame: Frame, credit: Instant) -> Self {
        Self {
            source: Received::new(frame, credit),
            edits: BTreeMap::new(),
        }
    }

    pub(crate) fn publish(&mut self, frame: Frame, credit: Instant) {
        // IPC sequence advances even when Host repeats a retained snapshot.
        if self.source.frame().generation != frame.generation {
            self.edits.clear();
        }
        self.source = Received::new(frame, credit);
    }

    pub(crate) fn sample(&self, address: u16, now: Instant) -> Option<Sample> {
        let mut sample = self.source.sample(address, now)?;
        if let Some(&(value, filetime)) = self.edits.get(&address) {
            sample.value = value;
            sample.filetime = filetime;
            // OPC_QUALITY_LOCAL_OVERRIDE never promotes uncertain or inactive data to Good.
            if sample.quality == 0xc0 {
                sample.quality = 0xd8;
            }
        }
        Some(sample)
    }

    pub(crate) fn write(
        &mut self,
        address: u16,
        value: Value,
        filetime: u64,
        now: Instant,
    ) -> Result<(), WriteError> {
        let source = self
            .source
            .sample(address, now)
            .ok_or(WriteError::UnknownItem)?;
        if std::mem::discriminant(&source.value) != std::mem::discriminant(&value) {
            return Err(WriteError::BadType);
        }
        self.edits.insert(address, (value, filetime));
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{sync::Arc, time::Duration};

    #[test]
    fn new_capture_restores_native_values_and_writer_metadata()
    -> Result<(), Box<dyn std::error::Error>> {
        let now = Instant::now();
        let mut frame = Frame {
            sequence: 1,
            generation: 1,
            capture_age: Some(Duration::ZERO),
            completion_age: Some(Duration::ZERO),
            status: 1,
            snapshot: Some(Arc::new(icem_bus::Snapshot::decode(include_bytes!(
                "../../../tests/fixtures/bus-v5-minimal.bin"
            ))?)),
        };
        let mut mirror = Mirror::new(frame.clone(), now);
        let source = mirror.sample(10, now).ok_or("missing source")?;
        assert_eq!(source.value.raw_bits(), 0x7fc01234);
        assert_eq!(
            mirror.write(5, Value::Word(3), 9, now),
            Err(WriteError::UnknownItem)
        );
        assert_eq!(mirror.write(10, Value::Float32(-0.0), 9, now), Ok(()));
        assert_eq!(
            mirror.write(10, Value::Word(7), 11, now),
            Err(WriteError::BadType)
        );
        let edited = mirror.sample(10, now).ok_or("missing edit")?;
        assert_eq!(edited.value.raw_bits(), 0x80000000);
        assert_eq!((edited.quality, edited.filetime), (0xd8, 9));
        assert_eq!(
            mirror.source.sample(10, now).map(|s| s.value.raw_bits()),
            Some(0x7fc01234)
        );

        frame.sequence += 1;
        frame.status = 2;
        mirror.publish(frame.clone(), now);
        let retained = mirror.sample(10, now).ok_or("missing retained value")?;
        assert_eq!(
            (retained.value.raw_bits(), retained.quality),
            (0x80000000, 0x44)
        );
        frame.sequence += 1;
        frame.generation += 1;
        frame.status = 1;
        mirror.publish(frame, now);
        let restored = mirror.sample(10, now).ok_or("missing restored value")?;
        assert_eq!(restored.value.raw_bits(), source.value.raw_bits());
        assert_eq!(
            (restored.quality, restored.filetime),
            (source.quality, source.filetime)
        );
        Ok(())
    }
}
