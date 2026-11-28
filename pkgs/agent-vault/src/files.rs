use std::{
    fs, io,
    path::{Path, PathBuf},
};

#[derive(Debug, thiserror::Error)]
pub(crate) enum ReadValueError {
    #[error("Read {path}")]
    Read {
        path: PathBuf,
        #[source]
        source: io::Error,
    },
    #[error("{0} is empty")]
    Empty(PathBuf),
}

pub(crate) fn read_value(path: &Path) -> Result<String, ReadValueError> {
    let mut value = fs::read_to_string(path).map_err(|source| ReadValueError::Read {
        path: path.to_path_buf(),
        source,
    })?;
    if value.ends_with('\n') {
        value.pop();
        if value.ends_with('\r') {
            value.pop();
        }
    }
    if value.is_empty() {
        return Err(ReadValueError::Empty(path.to_path_buf()));
    }
    Ok(value)
}
