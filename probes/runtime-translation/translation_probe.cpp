#include <chrono>
#include <iostream>
#include <string>
#include "translate_kit/translate_kit.h"

// Synthetic, fixed fixture only. Nonzero exit when models are absent or fail.
// Output is an observation for human quality review, never a quality verdict.
int main(int argc, char** argv) {
  if (argc != 2) { std::cerr << "usage: translation_probe MODEL_DIRECTORY\n"; return 2; }
  std::string d(argv[1]);
  std::string model=d+"/model.heen.intgemm.alphas.bin";
  std::string vocab=d+"/vocab.heen.spm";
  std::string lex=d+"/lex.50.50.heen.s2t.bin";
  const char* vocabs[]={vocab.c_str()};
  tk_context* ctx=nullptr;
  if(tk_init(&ctx)!=TK_OK) { std::cerr<<tk_last_error()<<"\n"; return 3; }
  tk_model_spec spec={"he","en",model.c_str(),vocabs,1,lex.c_str(),nullptr,1};
  tk_model* m=nullptr;
  if(tk_load_model(ctx,&spec,&m)!=TK_OK) {
    std::cerr<<tk_last_error()<<"\n"; tk_shutdown(ctx); return 4;
  }
  const char* inputs[]={"חניה על מדרכה", "רכב חוסם מעבר חציה", "ענף שבור מעל מדרכה", "פנס רחוב אינו פועל", "אופניים נטושים ליד גדר", "כבל טעינה חוסם מעבר הולכי רגל"};
  int status=0;
  for(const char* input:inputs) {
    tk_translation_result r={};
    auto start=std::chrono::steady_clock::now();
    if(tk_translate(m,input,0,&r)!=TK_OK || !r.text || !r.text[0] || std::string(r.text)==input) {
      std::cerr<<"translation refused/empty/unchanged: "<<tk_last_error()<<"\n"; status=5;
    } else {
      auto ms=std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now()-start).count();
      std::cout<<input<<"\t"<<r.text<<"\t"<<ms<<" ms\n";
    }
    tk_translation_result_free(&r);
  }
  tk_model_close(m);
  tk_shutdown(ctx);
  return status;
}
