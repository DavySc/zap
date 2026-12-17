// zap — exec implementation
#include "exec.hpp"

#include <fstream>
#include <iostream>
#include <set>

#include "builtins.hpp"
#include "common.hpp"

namespace zap {
namespace {

enum class TokType { Word, Pipe, Lt, Gt, GtGt };
struct Tok {
    TokType type;
    std::string text;
};

// replace %NAME% occurrences with environment values (cmd.exe style);
// unknown names are left as literal text.
void expandVars(std::string& s) {
    size_t pos = 0;
    while ((pos = s.find('%', pos)) != std::string::npos) {
        size_t end = s.find('%', pos + 1);
        if (end == std::string::npos) break;
        if (end == pos + 1) { pos = end + 1; continue; }  // "%%"
        std::string name = s.substr(pos + 1, end - pos - 1);
        std::wstring val = wide(name);  // reuse conversion as validity check
        wchar_t buf[32768];
        DWORD n = GetEnvironmentVariableW(val.c_str(), buf, 32768);
        if (n > 0 && n < 32768) {
            std::string v = narrow(std::wstring(buf, n));
            s.replace(pos, end - pos + 1, v);
            pos += v.size();
        } else {
            pos = end + 1;
        }
    }
}

ParseResult tokenizeAndParse(std::string const& line) {
    ParseResult r;
    std::vector<Tok> toks;
    size_t i = 0, n = line.size();
    while (i < n) {
        char c = line[i];
        if (c == ' ' || c == '\t' || c == '\r') { i++; continue; }
        if (c == '|') { toks.push_back({TokType::Pipe}); i++; continue; }
        if (c == '<') { toks.push_back({TokType::Lt}); i++; continue; }
        if (c == '>') {
            if (i + 1 < n && line[i + 1] == '>') { toks.push_back({TokType::GtGt}); i += 2; }
            else toks.push_back({TokType::Gt}), i++;
            continue;
        }
        // accumulate a word; quotes toggle inside and are not stored
        std::string w;
        bool closed = true;
        while (i < n) {
            char ch = line[i];
            if (ch == '"') {
                i++;
                while (i < n && line[i] != '"') {
                    if (line[i] == '\\' && i + 1 < n && line[i + 1] == '"') { w += '"'; i += 2; }
                    else w += line[i++];
                }
                if (i < n) i++; else { closed = false; break; }
                continue;
            }
            if (ch == '\'') {
                i++;
                while (i < n && line[i] != '\'') w += line[i++];
                if (i < n) i++; else { closed = false; break; }
                continue;
            }
            if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '|' || ch == '<' || ch == '>') break;
            w += ch;
            i++;
        }
        if (!closed) {
            r.ok = false;
            r.error = "unmatched quote";
            return r;
        }
        expandVars(w);
        toks.push_back({TokType::Word, w});
    }

    // build stages
    Stage cur;
    bool anyWord = false;
    size_t t = 0;
    for (t = 0; t < toks.size(); ++t) {
        Tok const& tk = toks[t];
        switch (tk.type) {
            case TokType::Word:
                cur.argv.push_back(tk.text);
                anyWord = true;
                break;
            case TokType::Pipe:
                if (cur.argv.empty()) { r.ok = false; r.error = "unexpected '|'"; return r; }
                r.stages.push_back(std::move(cur));
                cur = Stage();
                anyWord = false;
                break;
            case TokType::Lt:
            case TokType::Gt:
            case TokType::GtGt:
                if (t + 1 >= toks.size() || toks[t + 1].type != TokType::Word) {
                    r.ok = false;
                    r.error = "missing file after redirection";
                    return r;
                }
                if (tk.type == TokType::Lt) cur.inFile = toks[t + 1].text;
                else { cur.outFile = toks[t + 1].text; cur.append = (tk.type == TokType::GtGt); }
                ++t;
                break;
        }
    }
    if (!cur.argv.empty()) r.stages.push_back(std::move(cur));
    else if (anyWord || !cur.inFile.empty() || !cur.outFile.empty()) {
        // unreachable with current tokenizer, kept for safety
        r.ok = false;
        r.error = "missing command";
    }
    return r;
}

// --- PATH handling -----------------------------------------------------------

std::vector<std::wstring> const& pathDirs() {
    static std::vector<std::wstring> dirs = [] {
        std::vector<std::wstring> v;
        wchar_t buf[32768];
        DWORD n = GetEnvironmentVariableW(L"PATH", buf, 32768);
        if (n == 0 || n >= 32768) return v;
        std::wstring p(buf, n);
        size_t start = 0;
        while (start <= p.size()) {
            size_t semi = p.find(L';', start);
            std::wstring part = p.substr(start, semi == std::string::npos ? std::string::npos : semi - start);
            // strip quotes
            size_t b = part.find_first_not_of(L"\"");
            size_t e = part.find_last_not_of(L"\"");
            if (b != std::string::npos && part[b] != L'\0') {
                part = part.substr(b, e - b + 1);
                if (!part.empty() && part.back() != L'\\') part += L'\\';
                v.push_back(part);
            }
            if (semi == std::string::npos) break;
            start = semi + 1;
        }
        return v;
    }();
    return dirs;
}

char const* const kExts[] = {".com", ".exe", ".bat", ".cmd"};

bool hasExeExt(std::string const& p) {
    std::string ext;
    size_t dot = p.find_last_of('.');
    if (dot != std::string::npos) ext = toLower(p.substr(dot));
    for (char const* e : kExts)
        if (ext == e) return true;
    return false;
}

}  // namespace

std::string resolveCommand(std::string const& name) {
    static std::unordered_map<std::string, std::string> cache;
    std::string key = toLower(name);
    auto it = cache.find(key);
    if (it != cache.end()) return it->second;

    std::string found;
    auto tryFile = [&](std::string const& p) {
        if (found.empty() && fileExists(p)) found = p;
    };

    if (name.find('/') != std::string::npos || name.find('\\') != std::string::npos ||
        (name.size() > 2 && name[1] == ':')) {
        tryFile(name);
        if (!hasExeExt(name))
            for (char const* e : kExts) tryFile(name + e);
    } else {
        for (std::wstring const& dir : pathDirs()) {
            std::string base = narrow(dir);
            tryFile(base + name);
            for (char const* e : kExts) tryFile(base + name + e);
            if (!found.empty()) break;
        }
    }
    cache.emplace(key, found);
    return found;
}

std::vector<std::string> const& pathCommandNames() {
    static std::vector<std::string> names = [] {
        std::set<std::string> s;
        std::error_code ec;
        for (std::wstring const& dir : pathDirs()) {
            std::filesystem::directory_iterator it(wide(narrow(dir)), ec), end;
            if (ec) continue;
            for (; it != end; it.increment(ec)) {
                if (ec) break;
                std::filesystem::path const& p = it->path();
                std::string ext = toLower(narrow(p.extension()));
                bool isExe = false;
                for (char const* e : kExts)
                    if (ext == e) isExe = true;
                if (!isExe) continue;
                s.insert(narrow(p.stem()));
            }
        }
        return std::vector<std::string>(s.begin(), s.end());
    }();
    return names;
}

// --- process spawning --------------------------------------------------------

namespace {

SECURITY_ATTRIBUTES kInherit = {sizeof(SECURITY_ATTRIBUTES), nullptr, TRUE};

HANDLE openReadFile(std::string const& p) {
    return CreateFileW(wide(p).c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE,
                       &kInherit, OPEN_EXISTING, 0, nullptr);
}

HANDLE openWriteFile(std::string const& p, bool append) {
    HANDLE h = CreateFileW(wide(p).c_str(), GENERIC_WRITE | (append ? FILE_APPEND_DATA : 0),
                           FILE_SHARE_READ, &kInherit, append ? OPEN_ALWAYS : CREATE_ALWAYS, 0,
                           nullptr);
    if (append && h != INVALID_HANDLE_VALUE) SetFilePointer(h, 0, nullptr, FILE_END);
    return h;
}

std::string quoteArg(std::string const& a) {
    bool need = a.empty() || a.find_first_of(" \t\"") != std::string::npos;
    if (!need) return a;
    std::string o = "\"";
    size_t bs = 0;
    for (char c : a) {
        if (c == '\\') { bs++; continue; }
        if (c == '"') {
            o.append(bs * 2 + 1, '\\');
            o += '"';
            bs = 0;
        } else {
            if (bs) { o.append(bs, '\\'); bs = 0; }
            o += c;
        }
    }
    if (bs) o.append(bs * 2, '\\');
    o += '"';
    return o;
}

std::string buildCmdline(std::string const& exe, std::vector<std::string> const& argv) {
    std::string cl;
    std::string lower = toLower(exe);
    if (lower.size() >= 4 && (lower.compare(lower.size() - 4, 4, ".bat") == 0 ||
                              lower.compare(lower.size() - 4, 4, ".cmd") == 0)) {
        // batch files need cmd.exe; wrap everything so quotes survive cmd's parser
        cl = "cmd.exe /c \"";
        cl += quoteArg(exe);
        for (size_t i = 1; i < argv.size(); ++i) cl += " " + quoteArg(argv[i]);
        cl += "\"";
    } else {
        cl = quoteArg(exe);
        for (size_t i = 1; i < argv.size(); ++i) cl += " " + quoteArg(argv[i]);
    }
    return cl;
}

}  // namespace

int runStages(ParseResult& pr, std::ostream& out, bool colorOut) {
    if (!pr.ok) {
        std::cerr << "zap: " << pr.error << "\n";
        return 2;
    }
    if (pr.stages.empty()) return 0;

    Stage& first = pr.stages[0];
    if (pr.stages.size() == 1 && isBuiltin(first.argv[0])) {
        if (!first.inFile.empty()) {
            std::cerr << "zap: '<' is not supported for builtins\n";
            return 2;
        }
        std::ofstream file;
        std::ostream* sink = &out;
        if (!first.outFile.empty()) {
            file.open(std::filesystem::path(wide(first.outFile)),
                      first.append ? std::ios::app : std::ios::trunc);
            if (!file) {
                std::cerr << "zap: cannot open " << first.outFile << "\n";
                return 1;
            }
            sink = &file;
        }
        return runBuiltin(first.argv, *sink, colorOut && sink == &out);
    }

    // external stages — chain via pipes with inherited std handles
    std::vector<HANDLE> procs;
    HANDLE prevRead = nullptr;
    int rc = 0;
    bool spawnedAny = false;

    for (size_t i = 0; i < pr.stages.size(); ++i) {
        Stage const& s = pr.stages[i];
        std::string exe = resolveCommand(s.argv[0]);
        if (exe.empty()) {
            std::cerr << "zap: command not found: " << s.argv[0] << "\n";
            if (prevRead) CloseHandle(prevRead);
            rc = 127;
            break;
        }
        std::wstring clw = wide(buildCmdline(exe, s.argv));

        HANDLE in, out;
        if (i == 0) {
            in = !s.inFile.empty() ? openReadFile(s.inFile) : GetStdHandle(STD_INPUT_HANDLE);
        } else {
            in = prevRead;
        }
        HANDLE nextRead = nullptr, nextWrite = nullptr;
        if (i + 1 < pr.stages.size()) {
            if (!CreatePipe(&nextRead, &nextWrite, &kInherit, 0)) {
                std::cerr << "zap: pipe creation failed\n";
                if (prevRead && i > 0) CloseHandle(prevRead);
                rc = 127;
                break;
            }
            out = nextWrite;
        } else {
            out = !s.outFile.empty() ? openWriteFile(s.outFile, s.append)
                                     : GetStdHandle(STD_OUTPUT_HANDLE);
        }
        HANDLE myIn = in, myOut = out;
        bool closeIn = (i > 0) || (!s.inFile.empty() && i == 0);
        bool closeOut = (i + 1 < pr.stages.size()) || (!s.outFile.empty());
        if (in == INVALID_HANDLE_VALUE) {
            std::cerr << "zap: cannot open " << s.inFile << "\n";
            if (nextWrite) CloseHandle(nextWrite);
            if (nextRead) CloseHandle(nextRead);
            rc = 1;
            break;
        }
        if (out == INVALID_HANDLE_VALUE) {
            std::cerr << "zap: cannot open " << s.outFile << "\n";
            if (closeIn && in) CloseHandle(in);
            if (nextRead) CloseHandle(nextRead);
            rc = 1;
            break;
        }

        STARTUPINFOW si{};
        si.cb = sizeof(si);
        si.dwFlags = STARTF_USESTDHANDLES;
        si.hStdInput = in;
        si.hStdOutput = out;
        si.hStdError = GetStdHandle(STD_ERROR_HANDLE);
        PROCESS_INFORMATION pi{};
        BOOL ok = CreateProcessW(nullptr, clw.data(), nullptr, nullptr, TRUE, 0, nullptr,
                                 nullptr, &si, &pi);

        if (closeIn && myIn) CloseHandle(myIn);
        if (closeOut && myOut) CloseHandle(myOut);
        if (nextWrite) CloseHandle(nextWrite);

        if (!ok) {
            std::cerr << "zap: failed to start " << s.argv[0] << " (error " << GetLastError()
                      << ")\n";
            if (nextRead) CloseHandle(nextRead);
            rc = 127;
            break;
        }
        CloseHandle(pi.hThread);
        procs.push_back(pi.hProcess);
        spawnedAny = true;
        prevRead = nextRead;
    }

    if (spawnedAny) {
        DWORD code = 0;
        for (HANDLE h : procs) WaitForSingleObject(h, INFINITE);
        GetExitCodeProcess(procs.back(), &code);
        rc = (int)code;
        for (HANDLE h : procs) CloseHandle(h);
    }
    return rc;
}

ParseResult parseLine(std::string const& line) {
    return tokenizeAndParse(line);
}

}  // namespace zap
