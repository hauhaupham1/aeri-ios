// The Rust core's C functions (core/src/lib.rs).
#include <stdbool.h>

void aeri_init(const char *data_dir, const char *time_zone, const char *language, const char *country);
void aeri_call(const char *request, void *ctx, void (*done)(void *ctx, const char *json, bool last));
