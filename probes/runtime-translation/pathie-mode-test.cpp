#include <cassert>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <unistd.h>
#include "path.hpp"
#include "pathie.hpp"
#include "errors.hpp"
int main() {
  const std::string name=u8"בדיקת-מודל.spm";
  assert(Pathie::utf8_to_filename(name)==name);
  assert(Pathie::filename_to_utf8(name)==name);
  assert(Pathie::convert_encodings("UTF-8","UTF-8",name)==name);
  bool refused=false;
  try { Pathie::convert_encodings("ISO-8859-1","UTF-8","x"); }
  catch(const Pathie::ErrnoError&) { refused=true; }
  assert(refused);
  refused=false;
  try { Pathie::Path::glob("*"); }
  catch(const Pathie::ErrnoError&) { refused=true; }
  assert(refused);
  char dir[]="/tmp/pathie-utf8-XXXXXX";
  assert(mkdtemp(dir));
  std::string path=std::string(dir)+"/"+name;
  FILE* f=fopen(path.c_str(),"wb"); assert(f); fputs("synthetic",f); fclose(f);
  Pathie::Path p(path);
  assert(p.exists());
  assert(p.basename().str()==name);
  assert(unlink(path.c_str())==0); assert(rmdir(dir)==0);
  puts("UTF8 explicit-file paths pass; glob and non-UTF8 conversions refuse");
}
