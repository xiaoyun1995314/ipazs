#ifndef FPBridge_h
#define FPBridge_h

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*appfp_progress_cb)(void *ctx, const char *relativePath, int status, int64_t size);

typedef void (*appfp_line_cb)(void *ctx, const char *line);

typedef bool (*appfp_cancel_cb)(void *ctx);

int appfp_zip_unpack(const char *ipaPath, const char *destDir, char *err, int errlen);

int appfp_zip_pack(const char *srcDir, const char *outPath, char *err, int errlen);

int appfp_count_targets(const char *appDir, int64_t *bytes);

/// 1 = 能创建可执行内存（签名带 dynamic-codesigning），0 = 不能
int appfp_exec_memory_available(void);

int appfp_decrypt_tree(const char *appDir,
                    appfp_progress_cb cb,
                    appfp_line_cb line,
                    appfp_cancel_cb shouldCancel,
                    void *ctx,
                    int *failed,
                    int *skipped,
                    char *err,
                    int errlen);

int appfp_probe_one(const char *path);

// Narrow single-file entry point used by the existing ipazs Swift pipeline.
int appfp_decrypt_file_simple(const char *in_path, const char *out_path);

#ifdef __cplusplus
}
#endif

#endif
