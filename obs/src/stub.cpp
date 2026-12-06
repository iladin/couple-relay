#include "obs.h"
#include <cstdio>
extern "C" {
void obs_init(void){std::fputs("stub init\n",stderr);}
void obs_request_begin(const char*,int){}
void obs_attr_str(const char*k,const char*v,int n){std::fprintf(stderr,"stub attr %s=%.*s\n",k,n,v);}
void obs_attr_int(const char*,long long){}
void obs_span_begin(const char*){} void obs_span_end(void){}
void obs_event(const char*){} void obs_error(const char*,const char*,int){}
void obs_request_end(int s,int e){std::fprintf(stderr,"stub end %d %d\n",s,e);}
void obs_shutdown(void){}
int obs_enabled(void){return 0;} long obs_dropped_attrs(void){return 0;}
}
