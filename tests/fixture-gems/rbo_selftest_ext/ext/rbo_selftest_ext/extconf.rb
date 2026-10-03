require "mkmf"
abort "zlib missing" unless have_header("zlib.h") && have_library("z", "zlibVersion")
create_makefile("rbo_selftest_ext/rbo_selftest_ext")
