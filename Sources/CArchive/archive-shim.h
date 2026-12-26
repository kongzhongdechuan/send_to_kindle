// Public libarchive ZIP APIs used here. macOS ships the library without archive.h.
#include <sys/types.h>
#include <stddef.h>
#include <stdint.h>

struct archive;
struct archive_entry;

struct archive *archive_read_new(void);
int archive_read_support_format_zip(struct archive *);
int archive_read_open_fd(struct archive *, int, size_t);
int archive_read_next_header(struct archive *, struct archive_entry **);
ssize_t archive_read_data(struct archive *, void *, size_t);
int archive_read_free(struct archive *);

struct archive_entry *archive_entry_new(void);
void archive_entry_free(struct archive_entry *);
void archive_entry_set_pathname(struct archive_entry *, const char *);
void archive_entry_set_filetype(struct archive_entry *, unsigned int);
void archive_entry_set_perm(struct archive_entry *, mode_t);
const char *archive_entry_pathname(struct archive_entry *);
mode_t archive_entry_filetype(struct archive_entry *);
int archive_entry_is_encrypted(struct archive_entry *);
void archive_entry_set_size(struct archive_entry *, int64_t);

struct archive *archive_write_new(void);
int archive_write_set_format_zip(struct archive *);
int archive_write_zip_set_compression_store(struct archive *);
int archive_write_open_filename(struct archive *, const char *);
int archive_write_header(struct archive *, struct archive_entry *);
ssize_t archive_write_data(struct archive *, const void *, size_t);
int archive_write_finish_entry(struct archive *);
int archive_write_close(struct archive *);
int archive_write_free(struct archive *);
