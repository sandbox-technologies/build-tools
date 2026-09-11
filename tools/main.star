load("@builtin//encoding.star", "json")
load("@builtin//path.star", "path")
load("@builtin//runtime.star", "runtime")
load("@builtin//struct.star", "module")
load("@config//main.star", upstream_init = "init")
load("@config//win_sdk.star", "win_sdk")
load("@config//gn_logs.star", "gn_logs")

# Installed by src/utils/cross-clang.ts, next to the Linux clang it runs.
cross_clang_wrapper = "buildtools/reclient_cfgs/chromium-browser-clang/clang_remote_wrapper"
linux_clang = "third_party/llvm-build/Release+Asserts_linux/bin/clang"

def init(ctx):
    mod = upstream_init(ctx)
    step_config = json.decode(mod.step_config)

    # Buildbarn doesn't support input_root_absolute_path so disable that
    for rule in step_config["rules"]:    
      input_root_absolute_path = rule.get("input_root_absolute_path", False)
      if input_root_absolute_path:
        rule.pop("input_root_absolute_path", None)

    # The RBE workers are Linux, so on macOS and Windows hosts run the clang
    # steps through a wrapper that swaps in a Linux clang on the worker.
    if runtime.os != "linux":
      for rule in step_config["rules"]:
        if rule["name"].startswith("clang/") or rule["name"].startswith("clang-cl/"):
          rule["remote_wrapper"] = "../../" + cross_clang_wrapper
          rule.setdefault("inputs", []).extend([cross_clang_wrapper, linux_clang])
      step_config.setdefault("executables", []).extend([cross_clang_wrapper, linux_clang])

    # Chromium's clang rules carry a 2m remote deadline sized for Google's RBE.
    # On the self-hosted Buildbarn pool a queued compile can legitimately wait
    # longer than that during a cold build; when it does, siso abandons the
    # action and (without -strict_remote) recompiles locally. Give compiles
    # 10m; links keep Chromium's own remote_link_timeout.
    for rule in step_config["rules"]:
      if (rule["name"].startswith("clang/") or rule["name"].startswith("clang-cl/")) and rule.get("timeout") == "2m":
        rule["timeout"] = "10m"
    if runtime.os == "darwin":
      # Chromium took these platforms from the stub rewrapper cfg; use the backend default.
      step_config["platforms"].update({
          "clang": step_config["platforms"]["default"],
          "clang_large": step_config["platforms"]["default"],          
      })      

    # Add additional Windows SDK headers needed by Electron. Use
    # win_sdk.enabled() (target_os == "win") rather than runtime.os so this
    # also applies when cross-compiling Windows on a Linux host.
    if win_sdk.enabled(ctx):
      win_toolchain_dir = win_sdk.toolchain_dir(ctx)
      sdk_version = gn_logs.read(ctx).get("windows_sdk_version")
      if win_toolchain_dir and sdk_version and (win_toolchain_dir + ":headers") in step_config["input_deps"]:
        step_config["input_deps"][win_toolchain_dir + ":headers"].extend([
          # third_party/electron_node/deps/uv/include/uv/win.h includes mswsock.h
          path.join(win_toolchain_dir, "Windows Kits/10/Include", sdk_version, "um/mswsock.h"),
          # third_party/electron_node/src/debug_utils.cc includes lm.h
          path.join(win_toolchain_dir, "Windows Kits/10/Include", sdk_version, "um/Lm.h"),
        ])

    if runtime.os == "windows":
      # Chromium took these platforms from the stub rewrapper cfg; use the backend default.
      step_config["platforms"].update({
          "clang-cl": step_config["platforms"]["default"],
          "clang-cl_large": step_config["platforms"]["default"],
          "lld-link": step_config["platforms"]["default"],
      })

    return module(
      "config",
      step_config = json.encode(step_config),
      filegroups = mod.filegroups,
      handlers = mod.handlers,
    )
