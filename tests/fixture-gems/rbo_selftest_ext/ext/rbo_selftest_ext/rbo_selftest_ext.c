#include <ruby.h>
#include <zlib.h>

static VALUE hello(VALUE self) { return rb_str_new_cstr("native-ok"); }
static VALUE zver(VALUE self) { return rb_str_new_cstr(zlibVersion()); }

void Init_rbo_selftest_ext(void) {
  VALUE m = rb_define_module("RboSelftestExt");
  rb_define_module_function(m, "hello", hello, 0);
  rb_define_module_function(m, "zlib_version", zver, 0);
}
