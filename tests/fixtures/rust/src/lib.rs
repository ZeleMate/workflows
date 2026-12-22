//! Fixture.

/// Return a greeting. Replace with real code.
#[must_use]
pub fn greet(name: &str) -> String {
    format!("Hello, {name}!")
}

/// Return a louder greeting, or a fallback when empty.
#[must_use]
pub fn shout(name: &str) -> String {
    let trimmed = name.trim();
    if trimmed.is_empty() {
        String::from("HELLO!")
    } else {
        let upper = trimmed.to_uppercase();
        format!("HELLO, {upper}!")
    }
}

#[cfg(test)]
mod tests {
    use super::greet;
    use proptest::prelude::*;

    #[test]
    fn greets_by_name() {
        assert_eq!(greet("world"), "Hello, world!");
    }

    proptest! {
        #[test]
        fn always_contains_name(name in ".*") {
            prop_assert!(greet(&name).contains(&name));
        }
    }
}
