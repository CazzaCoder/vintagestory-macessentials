// Unit test of m4i::vertexIsScreenTriangle (m4_shaders/screentri.mm): the game's idiom is recognised, and every
// variation that could move a vertex, or hide a change from a text check, is refused.
#include <cstdio>
#include <string>

#include "m4_shaders/m4_internal.h"

static int failures = 0, checks = 0;
static void expect(bool want, const std::string &src, const char *what) {
    checks++;
    bool got = vsm::m4i::vertexIsScreenTriangle(src);
    if (got != want) {
        failures++;
        printf("FAIL %s: expected %d\n", what, want ? 1 : 0);
    }
}

int main() {
    const std::string head = "#version 330 core\n#define FXAA 1\nuniform vec2 frameSize;\nout vec2 uv;\n";
    const std::string idiom =
        "    float x = -1.0 + float((gl_VertexID & 1) << 2);\n"
        "    float y = -1.0 + float((gl_VertexID & 2) << 1);\n"
        "    gl_Position = vec4(x, y, 0, 1);\n";
    auto prog = [&](const std::string &before, const std::string &after) {
        return head + "void main(void)\n{\n" + before + idiom + after + "}\n";
    };
    // accepted
    expect(true, prog("", "    uv = vec2((x+1.0) * 0.5, (y + 1.0) * 0.5);\n"), "the game's idiom");
    expect(true, prog("    // comment x = 3;\n", "    /* y = 2; */ float p = 1.0 / frameSize.y;\n"), "comments and a swizzle .y");
    expect(true, head + "void main()\n{\n" + idiom + "}\n", "main()");
    expect(true, prog("", "    for (int i = 0; i < 4; i++) { uv = vec2(x * i, 1.0) + y; }\n"), "reads inside a loop");
    // refused
    expect(false, prog("", "    x += 1.0;\n"), "x modified after");
    expect(false, prog("", "    y = 2.0;\n"), "y assigned after");
    expect(false, prog("", "    x++;\n"), "x++");
    expect(false, prog("", "    ++y;\n"), "++y");
    expect(false, prog("", "    gl_Position.y = 0.0;\n"), "gl_Position written again");
    expect(false, prog("", "    gl_Position *= 2.0;\n"), "gl_Position scaled");
    expect(false, prog("", "    float f; vec2 m = modf(uv, f); float k = modf(1.5, x);\n"), "x as an out argument");
    expect(false, prog("", "    { float x = 5.0; uv = vec2(x); }\n"), "x redeclared in a block");
    expect(false, prog("    if (frameSize.x > 0.0) return;\n", ""), "return before");
    expect(false, head + "#ifdef FXAA\n#endif\nvoid main(void)\n{\n" + idiom + "}\n", "conditional compilation");
    expect(false, head + "#define x 2.0\nvoid main(void)\n{\n" + idiom + "}\n", "#define x");
    expect(false, head + "#define vec4(a,b,c,d) vec4(a*2.0,b,c,d)\nvoid main(void)\n{\n" + idiom + "}\n", "function-like macro");
    expect(false, head + "float f(float a) { return a; }\nvoid main(void)\n{\n" + idiom + "}\n", "a second function");
    expect(false, head + "void main(void)\n{\n    if (frameSize.x > 0.0) {\n" + idiom + "    }\n}\n", "inside a condition");
    expect(false, head + "void main(void)\n{\n    float x = -1.0 + float((gl_VertexID & 1) << 2);\n    float y = -1.0 + float((gl_VertexID & 1) << 1);\n    gl_Position = vec4(x, y, 0, 1);\n}\n", "wrong bit for y");
    expect(false, head + "void main(void)\n{\n    float x = -1.0 + float((gl_VertexID & 1) << 2);\n    float y = -1.0 + float((gl_VertexID & 2) << 1);\n    gl_Position = vec4(x, y, 0.5, 1);\n}\n", "other z");
    expect(false, head + "void main(void)\n{\n    float x = -1.0 + float((gl_VertexID & 1) << 2);\n    float y = -1.0 + float((gl_VertexID & 2) << 1);\n    gl_Position = vec4(y, x, 0, 1);\n}\n", "x and y swapped");
    expect(false, head + "float x;\nvoid main(void)\n{\n" + idiom + "}\n", "a global x");
    expect(false, head + "void main(void)\n{\n    gl_Position = vec4(x, y, 0, 1);\n}\n", "no declarations");
    expect(false, "#version 330 core\nuniform B { float x; };\nvoid main(void)\n{\n" + idiom + "}\n", "a uniform block");
    printf("test_screentri: %d checks, %d failures\n", checks, failures);
    return failures ? 1 : 0;
}
