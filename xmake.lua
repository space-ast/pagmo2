-- pagmo2 的 XMake 构建脚本
option("build_tests")
    set_default(false)
    set_showmenu(true)
    set_description("Build the test suite.")
option_end()

option("build_benchmarks")
    set_default(false)
    set_showmenu(true)
    set_description("Build the benchmarks.")
option_end()

option("build_tutorials")
    set_default(false)
    set_showmenu(true)
    set_description("Build the C++ tutorials.")
option_end()

option("with_eigen3")
    set_default(false)
    set_showmenu(true)
    set_description("Enable features depending on Eigen3 (such as CMAES). Requires Eigen3.")
option_end()

option("with_nlopt")
    set_default(false)
    set_showmenu(true)
    set_description("Enable wrappers for the NLopt algorithms.")
option_end()

option("with_ipopt")
    set_default(false)
    set_showmenu(true)
    set_description("Enable the wrapper for the Ipopt solver.")
option_end()

option("enable_fork_island")
    add_cincludes("sys/types.h", "sys/wait.h", "unistd.h")
    add_cfuncs("fork")
    set_configvar("PAGMO_WITH_FORK_ISLAND", 1)
    set_configvar("PAGMO_HAVE_PTHREAD_ATFORK", 1)
option_end()

rule("boost_runtime")
    on_load(function (target)
        target:add("defines", "BOOST_ALLOW_DEPRECATED_HEADERS")
        local boost = target:pkg("boost")
        if boost then
            target:add("runenvs", "PATH", boost:installdir("bin"))
        end
    end)
rule_end()

set_version("2.20.0")
set_languages("c++17")

add_rules("mode.debug", "mode.release", "mode.releasedbg", "mode.minsizerel")
add_rules("boost_runtime")

add_options("build_tests", "build_benchmarks", "build_tutorials")
add_options("with_eigen3", "with_nlopt", "with_ipopt", "enable_fork_island")

add_requires("boost", {configs = {shared = true, graph = true, serialization = true, test = true}})
add_requires("tbb")

if has_config("with_eigen3") then
    add_requires("eigen")
end
if has_config("with_nlopt") then
    add_requires("nlopt")
end
if has_config("with_ipopt") and not is_plat("windows") then
    add_requires("coin-or-ipopt")
    -- xmake-repo 的 mumps 包自检会链接静态 Fortran MUMPS 库，但没有链接gfortran 运行时
    -- 包自检的 ldflags 会排在链接库之前，因此需要暂时关闭 --as-needed，避免运行时库被丢弃
    if is_plat("linux") then
        add_requireconfs("**.mumps", {configs = {ldflags = "-Wl,--no-as-needed -lgfortran -Wl,--as-needed"}})
        -- 系统 Lapack 的 fetch 信息可能缺少 linkdirs，导致 coin-or-ipopt 安装失败；
        -- 这里强制从源码构建 Lapack。
        add_requireconfs("**.lapack", {system = false})
    end
end

add_cxflags("-fno-assume-unique-vtables")
if is_plat("windows") then
    add_defines("NOMINMAX", "WIN32_LEAN_AND_MEAN")
    add_cxflags("/wd4459", "/wd4127", "/wd4702", "/wd4251", "/wd4701", "/bigobj", "/permissive-")
elseif is_plat("mingw") then
    add_defines("NOMINMAX", "WIN32_LEAN_AND_MEAN")
    add_cxflags("-Wa,-mbig-obj")
elseif is_plat("linux", "bsd") then
    add_cxflags("-pthread")
    add_syslinks("pthread", "dl", "m")
elseif is_plat("macosx") then
    add_cxflags("-pthread")
    add_syslinks("pthread")
end

-- xmake-repo 的 tbb 包默认还会链接 tbbmalloc_proxy。并发 fork 时继承的
-- TBB 分配器锁可能让子进程死锁，这里只链接 TBB 本体（与 CMake 保持一致）。
local tbb_links = is_mode("debug") and "tbb_debug" or "tbb"

target("pagmo2")
    set_kind("$(kind)")
    add_files("src/**.cpp|**/cmaes.cpp|**/xnes.cpp|**/nlopt.cpp|**/ipopt.cpp|**/fork_island.cpp")
    if is_kind("static") then
        set_configvar("PAGMO_STATIC_BUILD", 1)
    else
        add_defines("pagmo_EXPORTS")
    end
    if has_package("eigen") then
        add_files("src/algorithms/cmaes.cpp", "src/algorithms/xnes.cpp")
        set_configvar("PAGMO_WITH_EIGEN3", 1)
    end
    if has_package("nlopt") then
        add_files("src/algorithms/nlopt.cpp")
        set_configvar("PAGMO_WITH_NLOPT", 1)
    end
    if has_package("coin-or-ipopt") then
        add_files("src/algorithms/ipopt.cpp")
        set_configvar("PAGMO_WITH_IPOPT", 1)
    end
    if has_config("enable_fork_island") then
        add_files("src/islands/fork_island.cpp")
    end
    add_headerfiles("include/(**.hpp)")
    add_headerfiles("$(builddir)/include/(**.hpp)")
    add_includedirs("include", {public = true})
    add_includedirs("$(builddir)/include", {public = true})
    add_packages("tbb", {links = tbb_links})
    add_packages("boost", {public = true})
    add_packages("eigen", {public = true})
    add_packages("nlopt", {public = true})
    add_packages("coin-or-ipopt", {public = true})

    set_configdir("$(builddir)/include/pagmo")
    add_configfiles("config.xmake.hpp.in", {filename = "config.hpp"})

target_end()

if has_config("build_tests") then
    local skip_tests = {
        cmaes = not has_package("eigen"),
        eigen3_serialization = not has_package("eigen"),
        xnes = not has_package("eigen"),
        nlopt = not has_package("nlopt"),
        ipopt = not has_package("coin-or-ipopt"),
        fork_island = not has_config("enable_fork_island"),
    }
    for _, testfile in ipairs(os.files("tests/*.cpp")) do
        local name = path.basename(testfile)
        if not skip_tests[name] then
            target("test_" .. name)
                set_kind("binary")
                set_default(false)
                add_files(testfile)
                add_deps("pagmo2")
                add_packages("boost")
                add_packages("tbb", {links = tbb_links})
                add_packages("eigen")
                add_packages("nlopt")
                add_packages("coin-or-ipopt")
                if name == "hypervolume" then
                    -- 该测试会相对于 tests 目录读取数据文件
                    add_tests("default", { group = "unit", rundir = path.join(os.scriptdir(), "tests") })
                else
                    add_tests("default", {group = "unit"})
                end
            target_end()
        end
    end
end

if has_config("build_tutorials") then
    for _, tutorialfile in ipairs(os.files("tutorials/*.cpp")) do
        local name = path.basename(tutorialfile)
        target(name)
            set_kind("binary")
            set_default(false)
            add_files(tutorialfile)
            add_deps("pagmo2")
            add_packages("boost")
            add_tests("default", {group = "tutorials"})
        target_end()
    end
end

if has_config("build_benchmarks") then
    for _, benchmarkfile in ipairs(os.files("benchmarks/*.cpp")) do
        local name = path.basename(benchmarkfile)
        target(name)
            set_kind("binary")
            set_default(false)
            add_files(benchmarkfile)
            add_deps("pagmo2")
            add_packages("boost")
        target_end()
    end
end
