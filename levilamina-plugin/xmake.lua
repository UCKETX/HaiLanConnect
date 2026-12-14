add_rules("mode.debug", "mode.release")

add_repositories("levimc-repo https://github.com/LiteLDev/xmake-repo.git")

option("target_type")
    set_default("server")
    set_showmenu(true)
    set_values("server", "client")
option_end()

-- 对应 BDS 1.26.60 / LeviLamina 26.60.9
add_requires("levilamina 26.60.9", {configs = {target_type = get_config("target_type")}})
add_requires("levibuildscript")
add_requires("boost", {configs = {header_only = true, filesystem = false}})
add_requires("openssl3")

if not has_config("vs_runtime") then
    set_runtimes("MD")
end

local function read_project_version()
    local verFile = path.join(os.scriptdir(), "..", "VERSION")
    if os.isfile(verFile) then
        local content = io.readfile(verFile)
        if content then
            local trimmed = content:match("^%s*(.-)%s*$")
            if trimmed and #trimmed > 0 then
                return trimmed
            end
        end
    end
    return "1.0.0"
end

local modVer = read_project_version()

target("HaiLanConnect")
    set_version(modVer)
    add_rules("@levibuildscript/linkrule")
    add_rules("@levibuildscript/modpacker", {
        modName = "HaiLanConnect",
        modVersion = modVer
    })
    if is_plat("windows") then
        add_defines(
            "NOMINMAX",
            "UNICODE",
            "WIN32_LEAN_AND_MEAN",
            "_WIN32_WINNT=0x0A00",
            "_HAS_CXX23=1",
            "BOOST_ALL_NO_LIB",
            "BOOST_ERROR_CODE_HEADER_ONLY",
            'HAILAN_PLUGIN_VERSION="' .. modVer .. '"'
        )
        set_exceptions("none") -- 避免 xmake 默认 /EHsc 与 /EHa 冲突
        add_cxflags("/EHa", "/utf-8", "/W4", "/w44265", "/w44289", "/w44296", "/w45263", "/w44738", "/w45204")
        add_cxflags(
            "/EHs",
            "-Wno-microsoft-cast",
            "-Wno-invalid-offsetof",
            "-Wno-c++2b-extensions",
            "-Wno-microsoft-include",
            "-Wno-overloaded-virtual",
            "-Wno-ignored-qualifiers",
            "-Wno-missing-field-initializers",
            "-Wno-potentially-evaluated-expression",
            "-Wno-pragma-system-header-outside-header",
            "-Wno-deprecated-declarations",
            {tools = {"clang_cl"}}
        )
        add_syslinks("ws2_32", "psapi", "crypt32", "advapi32", "user32")
    end
    add_packages("levilamina", "boost", "openssl3")
    set_kind("shared")
    set_languages("c++20")
    set_symbols("debug")
    add_headerfiles("src/**.h")
    add_files("src/**.cpp")
    add_includedirs("src")
