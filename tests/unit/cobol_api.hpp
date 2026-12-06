// C++ wrappers over the COBOL subprograms (jsonscan, relrec, httpio).
// COBOL DISPLAY fields are fixed-width and space padded, so every wrapper
// pads/truncates to the exact widths the LINKAGE SECTIONs declare.
#pragma once
#include <cstring>
#include <string>
#include <vector>

extern "C" {
void jsonscan(char* body, int* body_len, char* key, int* key_len,
              int* scan_from, char* found, char* val_type, int* val_len,
              int* val_start, char* val);
void relrec(char* op, char* rec, int* id, char* from, char* to, char* ts,
            char* json, int* jlen, char* cd, char* txt, int* rc);
void httpio(char* op, int* fd, char* status, char* extra, char* buf1,
            int* len1, char* buf2, int* len2, char* eof);
}

namespace cobol {

inline std::string pad(const std::string& s, size_t n) {
  std::string r = s.substr(0, n);
  r.resize(n, ' ');
  return r;
}

// ---------------------------------------------------------------- jsonscan
constexpr size_t kBodyCap = 16400;  // LK-BODY size
constexpr char kSentinel = '#';     // pre-fill of the value buffer

struct Scan {
  bool found = false;
  char type = '?';
  int len = -1;
  int start = -1;
  std::string val;      // first `len` bytes of the value buffer (if 0<len<=8000)
  bool val_touched = false;  // value buffer was written by the scanner
};

// `key` includes its quotes, exactly as the relay passes it ("\"name\"").
// The body buffer is space padded like the relay's WS-BODY.
inline Scan scan(const std::string& body, const std::string& key,
                 int from = 1, size_t body_cap = kBodyCap) {
  std::vector<char> buf(body_cap > kBodyCap ? body_cap : kBodyCap, ' ');
  std::memcpy(buf.data(), body.data(), std::min(body.size(), buf.size()));
  std::string k = pad(key, 32);
  std::vector<char> val(8000, kSentinel);
  int blen = static_cast<int>(body.size());
  int klen = static_cast<int>(key.size());
  Scan r;
  char found = '?';
  jsonscan(buf.data(), &blen, const_cast<char*>(k.data()), &klen, &from,
           &found, &r.type, &r.len, &r.start, val.data());
  r.found = found == 'Y';
  r.val_touched = val[0] != kSentinel;
  if (r.len > 0 && r.len <= 8000) r.val.assign(val.data(), r.len);
  return r;
}

// ------------------------------------------------------------------ relrec
constexpr size_t kRecLen = 4670;

struct Decoded {
  int rc = -1;
  int id = -1;
  std::string from, to, ts, json;  // json: first jlen bytes
  int jlen = -1;
};

inline int call_relrec(char op, char* rec, int* id, std::string& from,
                       std::string& to, std::string& ts, char* json,
                       int* jlen, std::string& cd, std::string& txt) {
  int rc = -1;
  from = pad(from, 16);
  to = pad(to, 16);
  ts = pad(ts, 25);
  cd = pad(cd, 21);
  txt = pad(txt, 9);
  relrec(&op, rec, id, from.data(), to.data(), ts.data(), json, jlen,
         cd.data(), txt.data(), &rc);
  return rc;
}

// Returns rc; on rc==0 `rec` holds the 4670-byte record.
inline int encode(int id, const std::string& from, const std::string& to,
                  const std::string& ts, const std::string& json,
                  std::string& rec) {
  rec.assign(kRecLen, '~');  // sentinel: must stay untouched on error
  std::vector<char> j(4600, ' ');
  std::memcpy(j.data(), json.data(), std::min<size_t>(json.size(), 4600));
  int jlen = static_cast<int>(json.size());
  std::string f = from, t = to, s = ts, cd, txt;
  return call_relrec('E', rec.data(), &id, f, t, s, j.data(), &jlen, cd, txt);
}

inline Decoded decode(const std::string& rec) {
  std::string r = pad(rec, kRecLen);
  std::vector<char> j(4600, ' ');
  Decoded d;
  std::string f, t, s, cd, txt;
  int id = -1, jlen = -1;
  d.rc = call_relrec('D', r.data(), &id, f, t, s, j.data(), &jlen, cd, txt);
  d.id = id;
  d.jlen = jlen;
  d.from = f;
  d.to = t;
  d.ts = s;
  if (jlen > 0 && jlen <= 4600) d.json.assign(j.data(), jlen);
  return d;
}

// cd: CURRENT-DATE layout (21 bytes) or "" to use the clock.
inline std::string timestamp(const std::string& cd_in) {
  char rec[kRecLen];
  std::vector<char> j(4600, ' ');
  std::string f, t, s, cd = cd_in, txt;
  int id = 0, jlen = 0;
  call_relrec('T', rec, &id, f, t, s, j.data(), &jlen, cd, txt);
  return s;  // 25 bytes
}

inline std::string num_text(int n) {
  char rec[kRecLen];
  std::vector<char> j(4600, ' ');
  std::string f, t, s, cd, txt;
  int jlen = 0;
  call_relrec('N', rec, &n, f, t, s, j.data(), &jlen, cd, txt);
  return txt;  // 9 bytes, space padded
}

inline int relrec_bad_op() {
  char rec[kRecLen];
  std::vector<char> j(4600, ' ');
  std::string f, t, s, cd, txt;
  int id = 0, jlen = 0;
  return call_relrec('?', rec, &id, f, t, s, j.data(), &jlen, cd, txt);
}

// ----------------------------------------------------------------- httpio
class Http {
 public:
  Http() : b1_(320600, ' '), b2_(320600, ' ') {}

  std::string response(const std::string& status, const std::string& extra,
                       const std::string& body) {
    std::copy(body.begin(), body.end(), b1_.begin());
    return call('R', -1, status, extra, static_cast<int>(body.size()), b2_);
  }
  std::string error_body(const std::string& status) {
    return call('E', -1, status, "", 0, b1_);
  }
  // Read one line; returns the line without trailing padding.
  std::string read_line(int fd, bool* eof) {
    std::fill(b1_.begin(), b1_.end(), 'Z');
    std::string e = *eof ? "Y" : "N";
    int l1 = -1, l2 = 0;
    char op = 'L';
    std::string st = pad("", 40), ex = pad("", 100);
    httpio(&op, &fd, st.data(), ex.data(), b1_.data(), &l1, b2_.data(), &l2,
           e.data());
    *eof = e == "Y";
    last_line_padding_ok = b1_[8191] == ' ' || l1 == 8192;
    return std::string(b1_.data(), l1);
  }
  std::string read_body(int fd, int want, bool* eof) {
    std::fill(b1_.begin(), b1_.end(), ' ');
    std::string e = *eof ? "Y" : "N";
    int l1 = want, l2 = -1;
    char op = 'B';
    std::string st = pad("", 40), ex = pad("", 100);
    httpio(&op, &fd, st.data(), ex.data(), b1_.data(), &l1, b2_.data(), &l2,
           e.data());
    *eof = e == "Y";
    return std::string(b1_.data(), l2);
  }
  void write_all(int fd, const std::string& data) {
    std::copy(data.begin(), data.end(), b1_.begin());
    call('W', fd, "", "", static_cast<int>(data.size()), b2_);
  }
  bool last_line_padding_ok = true;

 private:
  std::string call(char op, int fd, const std::string& status,
                   const std::string& extra, int len1, std::vector<char>& out) {
    std::string st = pad(status, 40), ex = pad(extra, 100);
    int l1 = len1, l2 = 0;
    std::string eof = "N";
    httpio(&op, &fd, st.data(), ex.data(), b1_.data(), &l1, b2_.data(), &l2,
           eof.data());
    if (op == 'E') return std::string(b1_.data(), l1);
    if (op == 'R') return std::string(b2_.data(), l2);
    return "";
  }
  std::vector<char> b1_, b2_;
};

}  // namespace cobol
