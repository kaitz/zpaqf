/* Minimal libzpaq API harness for the MIX-update tail bug reproduction.
 * Usage: harness c <method>   compress stdin -> stdout
 *        harness d            decompress stdin -> stdout */
#include "libzpaq.h"
#include <stdio.h>
#include <stdlib.h>

namespace libzpaq {
void error(const char* msg) {
  fprintf(stderr, "harness: libzpaq: %s\n", msg);
  exit(1);
}
}

struct R : libzpaq::Reader {
  FILE* f;
  R(FILE* f) : f(f) {}
  int get() override { return fgetc(f); }
};
struct W : libzpaq::Writer {
  FILE* f;
  W(FILE* f) : f(f) {}
  void put(int c) override { fputc(c, f); }
};

int main(int argc, char** argv) {
  if (argc < 2) { fprintf(stderr, "usage: %s c <method> | d\n", argv[0]); return 2; }
  R r(stdin);
  W w(stdout);
  if (argv[1][0] == 'c') {
    if (argc < 3) return 2;
    libzpaq::compress(&r, &w, argv[2], nullptr, "");
  } else {
    libzpaq::decompress(&r, &w);
  }
  return 0;
}
