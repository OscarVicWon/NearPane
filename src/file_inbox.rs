use std::{
    fs::{self, DirBuilder},
    io::{self, ErrorKind},
    path::{Path, PathBuf},
};

pub(crate) const FILE_INBOX_NAME: &str = "NearPane Inbox";

pub(crate) fn create_file_inbox(home: &Path) -> io::Result<PathBuf> {
    if !home.is_absolute() || home.parent().is_none() {
        return Err(io::Error::new(ErrorKind::InvalidInput, "Invalid home directory"));
    }
    let path = home.join(FILE_INBOX_NAME);
    let mut builder = DirBuilder::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        builder.mode(0o700);
    }
    match builder.create(&path) {
        Ok(()) => Ok(path),
        Err(err) if err.kind() == ErrorKind::AlreadyExists => {
            let metadata = fs::symlink_metadata(&path)?;
            #[cfg(windows)]
            let is_reparse_point = {
                use std::os::windows::fs::MetadataExt;
                metadata.file_attributes() & 0x400 != 0
            };
            #[cfg(not(windows))]
            let is_reparse_point = false;
            if metadata.is_dir() && !is_reparse_point {
                Ok(path)
            } else {
                Err(io::Error::new(
                    ErrorKind::AlreadyExists,
                    "NearPane Inbox already exists and is not a regular folder",
                ))
            }
        }
        Err(err) => Err(err),
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::os::unix::fs::{symlink, PermissionsExt};

    #[test]
    fn creates_a_private_inbox_and_keeps_existing_files() -> io::Result<()> {
        let home = std::env::temp_dir().join(format!("nearpane-inbox-{}", std::process::id()));
        fs::create_dir(&home)?;
        let inbox = create_file_inbox(&home)?;
        assert_eq!(inbox, home.join("NearPane Inbox"));
        assert_eq!(fs::metadata(&inbox)?.permissions().mode() & 0o777, 0o700);

        let received = inbox.join("received.txt");
        fs::write(&received, "test file")?;
        assert_eq!(create_file_inbox(&home)?, inbox);
        assert_eq!(fs::read_to_string(&received)?, "test file");
        fs::remove_file(received)?;
        fs::remove_dir(&inbox)?;

        symlink(&home, &inbox)?;
        assert_eq!(create_file_inbox(&home).unwrap_err().kind(), ErrorKind::AlreadyExists);
        fs::remove_file(&inbox)?;
        fs::remove_dir(&home)?;
        Ok(())
    }
}
