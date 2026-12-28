//! Startup configuration must name fields. Serde structs also accept positional
//! sequences by default, which would let a field reorder switch protocols.
pub fn parse<'a, T: serde::Deserialize<'a>>(bytes: &'a [u8]) -> serde_json::Result<T> {
    if !bytes.trim_ascii_start().starts_with(b"{") {
        return Err(serde::de::Error::custom(
            "expected a JSON object with named fields",
        ));
    }
    serde_json::from_slice(bytes)
}
