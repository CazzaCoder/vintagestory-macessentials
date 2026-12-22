// M4: recognises vertex shaders whose gl_Position is the "screen-covering triangle from gl_VertexID" idiom
//
//     float x = -1.0 + float((gl_VertexID & 1) << 2);
//     float y = -1.0 + float((gl_VertexID & 2) << 1);
//     gl_Position = vec4(x, y, 0, 1);
//
// used by the game's fullscreen passes (final, blur, findbright, ssao, bilateralblur, luma, blit, transparentcompose,
// godrays, ...). For such a program, gl_VertexID 0, 1, 2 give the clip-space positions (-1,-1), (3,-1), (-1,3): one
// triangle that covers the whole clip square at depth 0.5, so a glDrawArrays(GL_TRIANGLES, 0, 3) with it rasterises
// every pixel of the viewport (M3 uses that to load nothing for a pass whose first draw overwrites its targets).
//
// The test is deliberately strict, so that a "yes" is a proof and not a guess. It answers yes only if all of these
// hold for the source as compiled:
//   - no conditional compilation (#if, #ifdef, #ifndef, #elif, #else, #endif) and no #define of any identifier the
//     idiom uses (x, y, float, vec4, gl_Position, gl_VertexID, main);
//   - exactly one function, `void main(void)` or `void main()`;
//   - the two declarations and the assignment above appear, in that order, at the top level of main's body (not
//     inside a block, loop or condition), with 0 / 0.0 and 1 / 1.0 accepted for the constants;
//   - `gl_Position` occurs nowhere else; `return` does not occur in main;
//   - every other occurrence of x and y is a plain read: not followed by an assignment operator or ++/--, not
//     preceded by ++/--, a type name or other identifier (a redeclaration) or ',' (a possible out argument of a
//     built-in such as modf). After '.', x and y are a member or swizzle of something else and are not the variables.
#include <cctype>
#include <cstring>
#include <string>
#include <vector>

#include "m4_shaders/m4_internal.h"

namespace vsm { namespace m4i {

namespace {

struct Tok { std::string s; int depth; };

// Comments removed, preprocessor lines checked, the rest split into identifiers, numbers and punctuation.
bool tokenize(const std::string &src, std::vector<Tok> *out) {
    static const char *const kIdiomNames[] = {"x", "y", "float", "vec4", "gl_Position", "gl_VertexID", "main"};
    size_t i = 0, n = src.size();
    int depth = 0;
    bool lineStart = true;
    while (i < n) {
        char c = src[i];
        if (c == '\n') { lineStart = true; i++; continue; }
        if (isspace((unsigned char)c)) { i++; continue; }
        if (c == '/' && i + 1 < n && src[i + 1] == '/') { while (i < n && src[i] != '\n') i++; continue; }
        if (c == '/' && i + 1 < n && src[i + 1] == '*') {
            size_t e = src.find("*/", i + 2);
            if (e == std::string::npos) return false;
            i = e + 2;
            continue;
        }
        if (c == '#' && lineStart) {
            size_t e = i;
            while (e < n && src[e] != '\n') {
                if (src[e] == '\\' && e + 1 < n && src[e + 1] == '\n') e++; // continued line
                e++;
            }
            std::string line = src.substr(i + 1, e - i - 1);
            size_t a = line.find_first_not_of(" \t");
            std::string dir = a == std::string::npos ? "" : line.substr(a);
            if (!dir.compare(0, 2, "if") || !dir.compare(0, 4, "elif") || !dir.compare(0, 4, "else") || !dir.compare(0, 5, "endif"))
                return false;
            if (!dir.compare(0, 6, "define")) {
                size_t b = dir.find_first_not_of(" \t", 6);
                if (b == std::string::npos) return false;
                size_t f = b;
                while (f < dir.size() && (isalnum((unsigned char)dir[f]) || dir[f] == '_')) f++;
                std::string name = dir.substr(b, f - b);
                if (f < dir.size() && dir[f] == '(') return false; // function-like macro: refuse
                for (const char *k : kIdiomNames)
                    if (name == k) return false;
            } else if (!dir.compare(0, 5, "undef")) {
                return false;
            }
            i = e;
            continue;
        }
        lineStart = false;
        if (isalpha((unsigned char)c) || c == '_') {
            size_t b = i;
            while (i < n && (isalnum((unsigned char)src[i]) || src[i] == '_')) i++;
            out->push_back({src.substr(b, i - b), depth});
            continue;
        }
        if (isdigit((unsigned char)c) || (c == '.' && i + 1 < n && isdigit((unsigned char)src[i + 1]))) {
            size_t b = i;
            while (i < n && (isalnum((unsigned char)src[i]) || src[i] == '.')) i++;
            out->push_back({src.substr(b, i - b), depth});
            continue;
        }
        // punctuation: two-character operators first
        static const char *const kOps[] = {"<<=", ">>=", "<<", ">>", "++", "--", "+=", "-=", "*=", "/=", "%=", "&=", "|=",
                                           "^=", "==", "!=", "<=", ">=", "&&", "||", "^^"};
        bool matched = false;
        for (const char *op : kOps) {
            size_t L = strlen(op);
            if (!src.compare(i, L, op)) {
                out->push_back({op, depth});
                i += L;
                matched = true;
                break;
            }
        }
        if (matched) continue;
        if (c == '{') { out->push_back({"{", depth}); depth++; i++; continue; }
        if (c == '}') { depth--; if (depth < 0) return false; out->push_back({"}", depth}); i++; continue; }
        out->push_back({std::string(1, c), depth});
        i++;
    }
    return depth == 0;
}

bool isNum(const std::string &s, double v) {
    if (s.empty() || !(isdigit((unsigned char)s[0]) || s[0] == '.')) return false;
    char *end = nullptr;
    std::string t = s;
    if (!t.empty() && (t.back() == 'f' || t.back() == 'F')) t.pop_back();
    double d = strtod(t.c_str(), &end);
    return end && *end == 0 && d == v;
}

// Matches `pattern` (space-separated tokens; "#0" / "#1" = the number 0 / 1 in any spelling) at toks[at...].
bool matchAt(const std::vector<Tok> &t, size_t at, const char *pattern, int depth, size_t *len) {
    std::vector<std::string> p;
    for (const char *s = pattern; *s;) {
        while (*s == ' ') s++;
        const char *b = s;
        while (*s && *s != ' ') s++;
        if (s > b) p.emplace_back(b, (size_t)(s - b));
    }
    if (at + p.size() > t.size()) return false;
    for (size_t k = 0; k < p.size(); k++) {
        const Tok &x = t[at + k];
        if (x.depth != depth) return false;
        if (p[k] == "#0") { if (!isNum(x.s, 0)) return false; }
        else if (p[k] == "#1") { if (!isNum(x.s, 1)) return false; }
        else if (p[k] == "#2") { if (!isNum(x.s, 2)) return false; }
        else if (x.s != p[k]) return false;
    }
    *len = p.size();
    return true;
}

bool isTypeOrIdent(const std::string &s) { return !s.empty() && (isalpha((unsigned char)s[0]) || s[0] == '_'); }

bool isAssignOp(const std::string &s) {
    return s == "=" || s == "+=" || s == "-=" || s == "*=" || s == "/=" || s == "%=" || s == "<<=" || s == ">>=" || s == "&=" ||
           s == "|=" || s == "^=" || s == "++" || s == "--";
}

} // namespace

bool vertexIsScreenTriangle(const std::string &source) {
    std::vector<Tok> t;
    if (!tokenize(source, &t)) return false;
    // Exactly one function: main. A function definition is `ident ident ( ... ) {` at depth 0.
    size_t mainBody = 0;
    int functions = 0;
    for (size_t i = 0; i + 1 < t.size(); i++) {
        if (t[i].depth != 0 || t[i].s != "{") continue;
        // walk back over the parameter list to the name
        if (i == 0 || t[i - 1].s != ")") return false; // a block at file scope that is not a function (uniform block, struct): refuse
        size_t j = i - 1;
        int paren = 0;
        for (;; j--) {
            if (t[j].s == ")") paren++;
            else if (t[j].s == "(") { if (--paren == 0) break; }
            if (j == 0) return false;
        }
        if (j < 2) return false;
        functions++;
        if (t[j - 1].s != "main" || t[j - 2].s != "void") return false;
        size_t L;
        if (!(matchAt(t, j, "( void ) {", 0, &L) || matchAt(t, j, "( ) {", 0, &L))) return false;
        mainBody = i + 1;
    }
    if (functions != 1 || !mainBody) return false;
    // The three statements, in order, at depth 1 of main.
    size_t px = 0, py = 0, pp = 0, lx = 0, ly = 0, lp = 0;
    for (size_t i = mainBody; i < t.size(); i++) {
        size_t L;
        if (!px && matchAt(t, i, "float x = - #1 + float ( ( gl_VertexID & #1 ) << #2 ) ;", 1, &L)) { px = i; lx = L; continue; }
        if (px && !py && matchAt(t, i, "float y = - #1 + float ( ( gl_VertexID & #2 ) << #1 ) ;", 1, &L)) { py = i; ly = L; continue; }
        if (px && py && !pp && matchAt(t, i, "gl_Position = vec4 ( x , y , #0 , #1 ) ;", 1, &L)) { pp = i; lp = L; continue; }
    }
    if (!px || !py || !pp) return false;
    for (size_t i = 0; i < t.size(); i++) {
        const bool inIdiom = (i >= px && i < px + lx) || (i >= py && i < py + ly) || (i >= pp && i < pp + lp);
        const std::string &s = t[i].s;
        if (s == "gl_Position" && !inIdiom) return false;
        if (s == "return" && i >= mainBody) return false;
        if ((s == "x" || s == "y") && !inIdiom) {
            if (i < mainBody) return false; // a global x or y
            const std::string &prev = i ? t[i - 1].s : std::string();
            const std::string &next = i + 1 < t.size() ? t[i + 1].s : std::string();
            if (prev == ".") continue; // a member or swizzle of something else (frameSize.y), not the variable
            if (isAssignOp(next) || prev == "++" || prev == "--" || prev == "," || isTypeOrIdent(prev)) return false;
        }
    }
    return true;
}

}} // namespace vsm::m4i
