// zap — common helpers: UTF conversion, config paths, small string utils
#pragma once

#include <windows.h>

#include <algorithm>
#include <filesystem>
#include <string>
#include <vector>

namespace zap {

// --- UTF-8 <-> UTF-16 conversion -------------------------------------------

inline std::wstring wide(std::string const& s) {
    if (s.empty()) return std::wstring();
    int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), nullptr, 0);
    std::wstring w((size_t)n, L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), w.data(), n);
    return w;
}

inline std::string narrow(std::wstring const& w) {
    if (w.empty()) return std::string();
    int n = WideCharToMultiByte(CP_UTF8, 0, w.data(), (int)w.size(), nullptr, 0, nullptr, nullptr);
    std::string s((size_t)n, '\0');
    WideCharToMultiByte(CP_UTF8, 0, w.data(), (int)w.size(), s.data(), n, nullptr, nullptr);
    return s;
}

inline std::string envStr(wchar_t const* name) {
    wchar_t buf[32768];
    DWORD n = GetEnvironmentVariableW(name, buf, 32768);
    if (n == 0 || n >= 32768) return std::string();
    return narrow(std::wstring(buf, n));
}

// --- fixed paths ------------------------------------------------------------

inline std::string const& homeDir() {
    static std::string h = envStr(L"USERPROFILE");
    return h;
}

inline std::string const& configDir() {
    static std::string dir = [] {
        std::string base = envStr(L"LOCALAPPDATA");
        if (base.empty()) base = homeDir();
        std::string d = base + "\\zap";
        std::error_code ec;
        std::filesystem::create_directories(wide(d), ec);
        return d;
    }();
    return dir;
}

inline std::string const& historyFile() {
    static std::string f = configDir() + "\\history.txt";
    return f;
}

inline std::string const& zdbFile() {
    static std::string f = configDir() + "\\dirs.db";
    return f;
}

// --- current directory ------------------------------------------------------

inline std::string currentDir() {
    wchar_t buf[32768];
    DWORD n = GetCurrentDirectoryW(32768, buf);
    return n > 0 && n < 32768 ? narrow(std::wstring(buf, n)) : std::string("C:\\");
}

// --- small string utils -----------------------------------------------------

inline std::string toLower(std::string s) {
    std::transform(s.begin(), s.end(), s.begin(), [](unsigned char c) {
        return (char)tolower(c);
    });
    return s;
}

inline std::string trimCopy(std::string const& s) {
    size_t b = s.find_first_not_of(" \t\r\n");
    if (b == std::string::npos) return std::string();
    size_t e = s.find_last_not_of(" \t\r\n");
    return s.substr(b, e - b + 1);
}

inline bool ciEqual(std::string const& a, std::string const& b) {
    return toLower(a) == toLower(b);
}

inline bool fileExists(std::string const& p) {
    std::error_code ec;
    return std::filesystem::exists(wide(p), ec);
}

inline bool isDirectory(std::string const& p) {
    std::error_code ec;
    return std::filesystem::is_directory(wide(p), ec);
}

// number of Unicode code points in a UTF-8 string
inline size_t cpCount(std::string const& s) {
    size_t n = 0;
    for (unsigned char c : s)
        if ((c & 0xC0) != 0x80) ++n;
    return n;
}

}  // namespace zap
