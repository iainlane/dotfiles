use std::{fs, path::Path};

pub fn version(project: &Path) -> Option<String> {
    let properties = fs::read_to_string(project.join("gradle.properties")).ok();
    if let Some(version) = properties.as_deref().and_then(properties_version) {
        return Some(version.to_owned());
    }

    let script = fs::read_to_string(project.join("build.gradle")).ok()?;
    script.lines().find_map(|line| {
        let assignment = line.strip_prefix("version ")?.trim_start();
        let value = assignment.strip_prefix('=').unwrap_or(assignment).trim();
        let quote = value.chars().next()?;
        if quote != '\'' && quote != '"' {
            return None;
        }
        let value = value.strip_prefix(quote)?;
        let (version, _) = value.split_once(quote)?;
        Some(version.to_owned())
    })
}

fn properties_version(contents: &str) -> Option<&str> {
    contents.lines().find_map(|line| {
        let (key, value) = line.split_once('=')?;
        (key.trim() == "version").then(|| value.trim())
    })
}

#[cfg(test)]
mod tests {
    use super::version;
    use std::path::Path;

    #[test]
    fn reads_groovy_version() {
        assert_eq!(
            version(Path::new("tests/gradle/groovy")).as_deref(),
            Some("1.4.0")
        );
    }

    #[test]
    fn properties_take_precedence() {
        assert_eq!(
            version(Path::new("tests/gradle/properties")).as_deref(),
            Some("2.0.0")
        );
    }

    #[test]
    fn reads_kotlin_version() {
        assert_eq!(
            version(Path::new("tests/gradle/kotlin")).as_deref(),
            Some("3.1.2")
        );
    }
}
