// Small self-contained JSON codec for GlassDrop. Original project code; MIT license.
// Strict duplicate-key rejection, bounded recursion, full JSON string escapes.
#pragma once
#include <cstdint>
#include <limits>
#include <map>
#include <string>
#include <vector>

namespace glassdrop {
struct Json {
    enum class Type { Null, Object, Array, String, Number, Bool };
    Type type = Type::Null;
    std::map<std::string, Json> object;
    std::vector<Json> array;
    std::string value;
    Json() = default;
    Json(const char* s) : type(Type::String), value(s) {}
    Json(const std::string& s) : type(Type::String), value(s) {}
    static Json obj() { Json j; j.type = Type::Object; return j; }
    static Json list() { Json j; j.type = Type::Array; return j; }
    static Json num(uint64_t n) { Json j; j.type = Type::Number; j.value = std::to_string(n); return j; }
    static Json boolean(bool b) { Json j; j.type = Type::Bool; j.value = b ? "true" : "false"; return j; }
    Json& operator[](const std::string& name) { type = Type::Object; return object[name]; }
    const Json& operator[](const std::string& name) const {
        static const Json empty;
        auto found = object.find(name);
        return type == Type::Object && found != object.end() ? found->second : empty;
    }
    bool string(std::string& result) const { if (type != Type::String) return false; result = value; return true; }
    std::string text(const std::string& fallback = "") const { return type == Type::String ? value : fallback; }
    bool unsignedInteger(uint64_t& result) const {
        if (type != Type::Number || value.empty()) return false;
        uint64_t number = 0;
        for (unsigned char c : value) {
            if (c < '0' || c > '9' || number > (std::numeric_limits<uint64_t>::max() - (c - '0')) / 10) return false;
            number = number * 10 + (c - '0');
        }
        result = number; return true;
    }
    static std::string quote(const std::string& text) {
        static const char* hex = "0123456789abcdef";
        std::string out = "\"";
        for (unsigned char c : text) {
            if (c == '"' || c == '\\') { out += '\\'; out += static_cast<char>(c); }
            else if (c < 0x20) { out += "\\u00"; out += hex[c >> 4]; out += hex[c & 15]; }
            else out += static_cast<char>(c);
        }
        out += '"'; return out;
    }
    std::string dump() const {
        if (type == Type::String) return quote(value);
        if (type == Type::Number || type == Type::Bool) return value;
        if (type == Type::Null) return "null";
        std::string out = type == Type::Object ? "{" : "[";
        bool first = true;
        if (type == Type::Object) for (const auto& item : object) {
            if (!first) out += ','; first = false; out += quote(item.first); out += ':'; out += item.second.dump();
        }
        else for (const auto& item : array) { if (!first) out += ','; first = false; out += item.dump(); }
        out += type == Type::Object ? '}' : ']'; return out;
    }
    static bool parse(const std::string& text, Json& output) {
        struct Parser {
            const std::string& s; size_t pos = 0, nodes = 0;
            void space() { while (pos < s.size() && (s[pos] == ' ' || s[pos] == '\t' || s[pos] == '\r' || s[pos] == '\n')) ++pos; }
            bool take(char c) { space(); if (pos < s.size() && s[pos] == c) { ++pos; return true; } return false; }
            bool hex4(uint32_t& n) {
                n = 0; if (pos + 4 > s.size()) return false;
                for (int i = 0; i < 4; ++i) { char c = s[pos++]; uint32_t d;
                    if (c >= '0' && c <= '9') d = c - '0'; else if (c >= 'a' && c <= 'f') d = c - 'a' + 10;
                    else if (c >= 'A' && c <= 'F') d = c - 'A' + 10; else return false;
                    n = n * 16 + d; }
                return true;
            }
            static void utf8(std::string& out, uint32_t c) {
                if (c <= 0x7f) out += static_cast<char>(c);
                else if (c <= 0x7ff) { out += static_cast<char>(0xc0 | (c >> 6)); out += static_cast<char>(0x80 | (c & 63)); }
                else if (c <= 0xffff) { out += static_cast<char>(0xe0 | (c >> 12)); out += static_cast<char>(0x80 | ((c >> 6) & 63)); out += static_cast<char>(0x80 | (c & 63)); }
                else { out += static_cast<char>(0xf0 | (c >> 18)); out += static_cast<char>(0x80 | ((c >> 12) & 63)); out += static_cast<char>(0x80 | ((c >> 6) & 63)); out += static_cast<char>(0x80 | (c & 63)); }
            }
            bool str(std::string& out) {
                space(); if (pos >= s.size() || s[pos++] != '"') return false;
                out.clear();
                while (pos < s.size()) {
                    unsigned char c = s[pos++];
                    if (c == '"') return true;
                    if (c < 0x20) return false;
                    if (c != '\\') { out += static_cast<char>(c); continue; }
                    if (pos >= s.size()) return false;
                    char escaped = s[pos++];
                    if (escaped == '"' || escaped == '\\' || escaped == '/') out += escaped;
                    else if (escaped == 'b') out += '\b'; else if (escaped == 'f') out += '\f';
                    else if (escaped == 'n') out += '\n'; else if (escaped == 'r') out += '\r'; else if (escaped == 't') out += '\t';
                    else if (escaped == 'u') {
                        uint32_t first; if (!hex4(first)) return false;
                        if (first >= 0xd800 && first <= 0xdbff) {
                            if (pos + 2 > s.size() || s[pos++] != '\\' || s[pos++] != 'u') return false;
                            uint32_t second; if (!hex4(second) || second < 0xdc00 || second > 0xdfff) return false;
                            first = 0x10000 + ((first - 0xd800) << 10) + second - 0xdc00;
                        } else if (first >= 0xdc00 && first <= 0xdfff) return false;
                        utf8(out, first);
                    } else return false;
                }
                return false;
            }
            bool parse(Json& out, unsigned depth) {
                if (depth > 24 || ++nodes > 10000) return false;
                space(); if (pos >= s.size()) return false;
                if (s[pos] == '{') {
                    ++pos; out = Json::obj(); space(); if (take('}')) return true;
                    for (;;) {
                        std::string key; if (!str(key) || !take(':') || out.object.count(key)) return false;
                        Json value; if (!parse(value, depth + 1)) return false; out.object.emplace(key, std::move(value));
                        if (take('}')) return true; if (!take(',')) return false;
                    }
                }
                if (s[pos] == '[') {
                    ++pos; out = Json::list(); if (take(']')) return true;
                    for (;;) { Json value; if (!parse(value, depth + 1)) return false; out.array.push_back(std::move(value));
                        if (take(']')) return true; if (!take(',')) return false; }
                }
                if (s[pos] == '"') { out.type = Type::String; return str(out.value); }
                for (const auto& literal : {std::string("true"), std::string("false"), std::string("null")}) {
                    if (s.compare(pos, literal.size(), literal) == 0) { pos += literal.size(); out.type = literal == "null" ? Type::Null : Type::Bool; out.value = literal; return true; }
                }
                size_t start = pos;
                if (s[pos] == '-') ++pos;
                if (pos >= s.size()) return false;
                if (s[pos] == '0') ++pos;
                else { if (s[pos] < '1' || s[pos] > '9') return false; while (pos < s.size() && s[pos] >= '0' && s[pos] <= '9') ++pos; }
                if (pos < s.size() && s[pos] == '.') { ++pos; size_t digits = pos;
                    while (pos < s.size() && s[pos] >= '0' && s[pos] <= '9') ++pos; if (pos == digits) return false; }
                if (pos < s.size() && (s[pos] == 'e' || s[pos] == 'E')) { ++pos;
                    if (pos < s.size() && (s[pos] == '+' || s[pos] == '-')) ++pos; size_t digits = pos;
                    while (pos < s.size() && s[pos] >= '0' && s[pos] <= '9') ++pos; if (pos == digits) return false; }
                out.type = Type::Number; out.value = s.substr(start, pos - start); return true;
            }
        } parser{text};
        Json parsed;
        if (!parser.parse(parsed, 0)) return false;
        parser.space(); if (parser.pos != text.size()) return false;
        output = std::move(parsed); return true;
    }
};
} // namespace glassdrop
