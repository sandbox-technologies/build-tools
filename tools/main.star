load("@builtin//encoding.star", "json")
load("@builtin//path.star", "path")
load("@builtin//runtime.star", "runtime")
load("@builtin//struct.star", "module")
load("@config//main.star", upstream_init = "init")
load("@config//win_sdk.star", "win_sdk")
load("@config//gn_logs.star", "gn_logs")

def enable_generators(ctx, step_config, filegroups):
    # Keep the change scoped to the Mac developer pool. Chromium disables
    # remote execution for local builds and for formatted Blink bindings.
    if runtime.os != "darwin" or ctx.flags.get("reapi_instance") != "projects/sol-rbe/instances/dev":
        return
    # Older Chromium branches do not ship the Linux Python filegroup.
    if "third_party/cpython3/linux-amd64:cpython3" not in filegroups:
        return
    logs = gn_logs.read(ctx)
    if logs.get("use_remoteexec") != "true":
        return

    # Match named rules, never the generic Python fallback. In particular,
    # only the two grit_strings rules have a complete set of translations.
    generators = [
        "grit/chrome_app_generated_resources",
        "grit/components_strings",
        "mojo/mojom_bindings_generator",
        "mojo/mojom_parser",
        "mojo/generate_type_mappings",
        "webui/minify_js",
        "webui/stylelint",
        # The matching Electron patches register these with their GN inputs.
        "build/write_buildflag_header",
        "devtools/run_with_restat",
        "devtools/run_with_stamp",
        "grit/preprocess_if_expr",
        "json_schema/compiler",
        "typescript/path_mappings",
        "webui/generate_grd",
        "polymer/css_to_wrapper",
        "polymer/html_to_wrapper",
        "devtools-frontend/build/generate_css_js_files",
    ]
    # Chromium normally attaches these scanners only on Google RBE.
    handlers = {
        "typescript/ts_library": "typescript_ts_library",
        "webui/eslint_ts": "webui_eslint_ts",
    }
    if logs.get("blink_enable_generated_code_formatting") == "false":
        generators.extend([
            "blink/build_web_idl_database",
            "blink/check_generated_file_list",
            "blink/collect_idl_files",
            "blink/generate_bindings",
            "blink/make_names",
            "blink/make_runtime_feature_state_contexts_headers",
            "blink/make_runtime_feature_state_contexts_impl",
            "blink/make_runtime_features",
            "blink/make_runtime_features_for_public",
            "blink/validate_web_idl",
        ])

    for rule in step_config["rules"]:
        name = rule["name"]
        if name not in generators and name not in handlers:
            continue
        if rule.get("input_root_absolute_path"):
            continue
        rule["remote"] = True
        # Include the cold worker startup and queue in the deadline.
        rule["timeout"] = "10m"
        if name in handlers:
            rule["handler"] = handlers[name]

def init(ctx):
    mod = upstream_init(ctx)
    step_config = json.decode(mod.step_config)

    enable_generators(ctx, step_config, mod.filegroups)

    # Buildbarn doesn't support input_root_absolute_path so disable that
    for rule in step_config["rules"]:    
      input_root_absolute_path = rule.get("input_root_absolute_path", False)
      if input_root_absolute_path:
        rule.pop("input_root_absolute_path", None)

    # Only wrap clang rules with a remote wrapper if not on Linux. These are currently only
    # needed for X-Compile builds, which run on Windows and Mac.
    if runtime.os != "linux":
      for rule in step_config["rules"]:
        if rule["name"].startswith("clang/") or rule["name"].startswith("clang-cl/"):
          rule["remote_wrapper"] = "../../buildtools/reclient_cfgs/chromium-browser-clang/clang_remote_wrapper"
          if "inputs" not in rule:
            rule["inputs"] = []
          rule["inputs"].append("buildtools/reclient_cfgs/chromium-browser-clang/clang_remote_wrapper")
          rule["inputs"].append("third_party/llvm-build/Release+Asserts_linux/bin/clang")

      if "executables" not in step_config:
        step_config["executables"] = []
      step_config["executables"].append("buildtools/reclient_cfgs/chromium-browser-clang/clang_remote_wrapper")
      step_config["executables"].append("third_party/llvm-build/Release+Asserts_linux/bin/clang")

    # Chromium's clang rules carry a 2m remote deadline sized for Google's RBE.
    # On the self-hosted Buildbarn pool a queued compile can legitimately wait
    # longer than that during a cold build; when it does, siso abandons the
    # action and (without -strict_remote) recompiles locally. Give compiles
    # 10m; links keep Chromium's own remote_link_timeout.
    for rule in step_config["rules"]:
      if (rule["name"].startswith("clang/") or rule["name"].startswith("clang-cl/")) and rule.get("timeout") == "2m":
        rule["timeout"] = "10m"
    if runtime.os == "darwin":
      # Update platforms to match our default siso config instead of reclient configs.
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
      # Update platforms to match our default siso config instead of reclient configs.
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
