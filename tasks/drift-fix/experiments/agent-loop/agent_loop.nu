#!/usr/bin/env nu

def script_dir [] {
  if "FILE_PWD" in ($env | columns) { $env.FILE_PWD } else { $env.PWD }
}

def normalize_backend [backend: string] {
  let value = ($backend | str downcase | str trim)
  match $value {
    "codex" => "codex"
    "claude" => "claude"
    "claude-code" => "claude"
    "copilot" => "copilot"
    "github-copilot" => "copilot"
    _ => { error make { msg: $"Unsupported backend '($backend)'. Use codex, claude, or copilot." } }
  }
}

def require_command [cmd: string] {
  if ((which $cmd) | is-empty) {
    error make { msg: $"Required command not found in PATH: ($cmd)" }
  }
}

def resolve_command_path [cmd: string] {
  let matches = (which $cmd)
  if ($matches | is-empty) {
    error make { msg: $"Required command not found in PATH: ($cmd)" }
  }

  $matches | first | get path
}

def now_stamp [] {
  date now | format date "%Y%m%d-%H%M%S"
}

def ensure_dir [path: string] {
  if not ($path | path exists) {
    mkdir $path
  }
}

def ensure_file [path: string, content: string] {
  if not ($path | path exists) {
    $content | save --raw $path
  }
}

def default_memory [] {
  [
    "# Agent Loop Memory"
    ""
    "Use this file as the compact handoff between autonomous runs. Keep it short and current."
    ""
    "## Objective"
    "- Achieve zero latency in a deterministic way without banned workarounds."
    "- Use REC->PLAY drift and onset/edge timing only as evidence toward that goal."
    ""
    "## Current Best Known State"
    "- Fill in after the first automated run."
    ""
    "## Active Hypotheses"
    "-"
    ""
    "## Latest Evidence"
    "-"
    ""
    "## Next Best Step"
    "-"
    ""
    "## Automation Notes"
    "-"
    ""
  ] | str join (char nl)
}

def git_capture [repo_root: string, ...git_args: string] {
  let args = (["-C", $repo_root] | append $git_args)
  let result = (do { run-external "git" ...$args } | complete)
  if $result.exit_code == 0 {
    $result.stdout
  } else {
    $"<git failed: ($result.stderr | str trim)>"
  }
}

def run_logged_external [
  cmd: string,
  args: list<string>,
  stdout_path: string,
  stderr_path: string,
] {
  "" | save --raw --force $stdout_path
  "" | save --raw --force $stderr_path

  do { run-external $cmd ...$args } 
    | tee { save --raw --force $stdout_path }
    | tee { each { print --raw $in } }
    | tee --stderr { save --raw --force $stderr_path }
    | tee --stderr { each { print --stderr --raw $in } }
    | complete
}

def parse_loop_status [text: string] {
  let markers = (
    $text
    | lines
    | where {|line| ($line | str trim | str downcase | str starts-with "agent_loop_status:") }
  )

  if ($markers | is-empty) {
    "continue"
  } else {
    $markers
    | last
    | str trim
    | str replace -r '(?i)^agent_loop_status:\s*' ''
    | str trim
    | str downcase
  }
}

def render_runtime_block [
  iteration: int,
  backend: string,
  repo_root: string,
  drift_root: string,
  plan_file: string,
  memory_file: string,
  session_dir: string,
  status_before: string,
  diffstat_before: string,
  loop_mode: string,
  max_iterations_label: string,
] {
  [
    "Runtime context:"
    $"- backend: ($backend)"
    $"- iteration: ($iteration)"
    $"- repo root: ($repo_root)"
    $"- drift workspace: ($drift_root)"
    $"- drift plan: ($plan_file)"
    $"- working memory: ($memory_file)"
    $"- session log dir: ($session_dir)"
    $"- loop mode: ($loop_mode)"
    $"- max iterations: ($max_iterations_label)"
    "- skills/revive-supreme/scripts/revive-supreme.nu is run immediately before the agent on every real iteration"
    "- after revive, prior game process state, caves, allocations, symbols, and Lua globals are gone"
    ""
    "Git status before this iteration:"
    (if ($status_before | str trim | is-empty) { "(clean)" } else { $status_before | str trim })
    ""
    "Git diff --stat before this iteration:"
    (if ($diffstat_before | str trim | is-empty) { "(no unstaged diff)" } else { $diffstat_before | str trim })
    ""
    "Finish protocol:"
    "- Update the working-memory file before you stop."
    "- End your final response with exactly one of:"
    "  AGENT_LOOP_STATUS: continue"
    "  AGENT_LOOP_STATUS: done"
    ""
  ] | str join (char nl)
}

def build_prompt [
  template_text: string,
  iteration: int,
  backend: string,
  repo_root: string,
  drift_root: string,
  plan_file: string,
  memory_file: string,
  session_dir: string,
  status_before: string,
  diffstat_before: string,
  loop_mode: string,
  max_iterations_label: string,
] {
  let runtime = (render_runtime_block $iteration $backend $repo_root $drift_root $plan_file $memory_file $session_dir $status_before $diffstat_before $loop_mode $max_iterations_label)
  [$template_text $runtime] | str join ((char nl) + (char nl))
}

def build_backend_command [
  backend: string,
  repo_root: string,
  prompt_text: string,
  final_path: string,
  model: string,
  extra_args: list<string>,
] {
  match $backend {
    "codex" => {
      mut args = [
        "exec"
        "--full-auto"
        "--cd"
        $repo_root
        "--color"
        "never"
        "--output-last-message"
        $final_path
      ]
      if ($model | str trim) != "" {
        $args = ($args | append ["--model" $model])
      }
      { cmd: "codex", args: ($args | append $extra_args | append [$prompt_text]) }
    }
    "claude" => {
      mut args = [
        "-p"
        "--output-format"
        "text"
        "--dangerously-skip-permissions"
      ]
      if ($model | str trim) != "" {
        $args = ($args | append ["--model" $model])
      }
      { cmd: "claude", args: ($args | append $extra_args | append [$prompt_text]) }
    }
    "copilot" => {
      let shim_path = (resolve_command_path "copilot")
      let shim_dir = ($shim_path | path dirname)
      let bundled_node = ($shim_dir | path join "node.exe")
      let loader_path = ($shim_dir | path join "node_modules" "@github" "copilot" "npm-loader.js")
      let node_cmd = (if ($bundled_node | path exists) { $bundled_node } else { "node" })

      if not ($loader_path | path exists) {
        error make { msg: $"Copilot loader not found at ($loader_path)" }
      }

      mut args = [
        $loader_path
        "-p"
        $prompt_text
        "-s"
        "--allow-all-tools"
        "--allow-all-paths"
        "--no-ask-user"
        "--stream"
        "off"
        "--no-color"
        "--no-alt-screen"
      ]
      if ($model | str trim) != "" {
        $args = ($args | append ["--model" $model])
      }
      { cmd: $node_cmd, args: ($args | append $extra_args) }
    }
  }
}

def write_iteration_metadata [
  path: string,
  backend: string,
  command: string,
  args: list<string>,
  exit_code: int,
  revive_exit_code: int,
  status: string,
  git_before: string,
  git_after: string,
  diff_before: string,
  diff_after: string,
] {
  {
    backend: $backend
    command: $command
    args: $args
    exit_code: $exit_code
    revive_exit_code: $revive_exit_code
    loop_status: $status
    git_status_before: $git_before
    git_status_after: $git_after
    diffstat_before: $diff_before
    diffstat_after: $diff_after
  } | to json | save --raw $path
}

def main [
  --backend(-b): string = "codex",
  --iterations(-n): int = 10,
  --until-done,
  --max-iterations: int = 0,
  --delay-sec(-d): int = 0,
  --model(-m): string = "",
  --backend-args-json: string = "[]",
  --prompt-file: string = "",
  --memory-file: string = "",
  --session-name: string = "",
  --continue-on-error,
  --dry-run,
  ...backend_args: string,
] {
  let backend = (normalize_backend $backend)
  if (not $until_done) and $iterations < 1 {
    error make { msg: "--iterations must be at least 1 unless --until-done is set." }
  }
  if $max_iterations < 0 {
    error make { msg: "--max-iterations must be 0 or greater." }
  }

  let loop_root = (script_dir | path expand)
  let drift_root = ($loop_root | path join ".." ".." | path expand)
  let repo_root = ($loop_root | path join ".." ".." ".." ".." | path expand)
  let plan_file = ($drift_root | path join "docs" "full_drift_test_plan.md")
  let revive_script = ($repo_root | path join "skills" "revive-supreme" "scripts" "revive-supreme.nu")
  let prompt_file = (
    if ($prompt_file | str trim) == "" {
      $loop_root | path join "agent_loop_prompt.md"
    } else {
      $prompt_file | path expand
    }
  )
  let memory_file = (
    if ($memory_file | str trim) == "" {
      $loop_root | path join "agent_loop_memory.md"
    } else {
      $memory_file | path expand
    }
  )
  let logs_root = ($drift_root | path join "logs" "agent-loop")
  let session_name = (if ($session_name | str trim) == "" { now_stamp } else { $session_name | str trim })
  let session_dir = ($logs_root | path join $session_name)
  let json_backend_args = (
    if ($backend_args_json | str trim) == "" {
      []
    } else {
      $backend_args_json | from json | each {|value| $value | into string }
    }
  )
  let all_backend_args = ($json_backend_args | append $backend_args)
  let loop_mode = (if $until_done { "until-done" } else { "bounded" })
  let max_iterations_label = (
    if $until_done {
      if $max_iterations == 0 { "unlimited" } else { $max_iterations | into string }
    } else {
      $iterations | into string
    }
  )

  if not $dry_run {
    ensure_dir $logs_root
    ensure_dir $session_dir
  }

  ensure_file $memory_file (default_memory)

  if not ($prompt_file | path exists) {
    error make { msg: $"Prompt file not found: ($prompt_file)" }
  }

  match $backend {
    "copilot" => { require_command "copilot" }
    _ => { require_command $backend }
  }

  if not ($revive_script | path exists) {
    error make { msg: $"Revive script not found: ($revive_script)" }
  }

  let template_text = (open --raw $prompt_file)

  print $"agent-loop backend=($backend) mode=($loop_mode) max=($max_iterations_label) session=($session_dir)"

  mut iteration = 1
  loop {
    if (not $until_done) and $iteration > $iterations {
      break
    }
    if $until_done and $max_iterations > 0 and $iteration > $max_iterations {
      print $"loop stopped at max-iterations=($max_iterations) without AGENT_LOOP_STATUS: done"
      break
    }

    let iter_name = ($iteration | into string | fill --alignment right --character "0" --width 2)
    let iter_dir = ($session_dir | path join $iter_name)
    if not $dry_run {
      ensure_dir $iter_dir
    }

    let git_before = (git_capture $repo_root "status" "--short")
    let diff_before = (git_capture $repo_root "diff" "--stat")
    let prompt_text = (build_prompt $template_text $iteration $backend $repo_root $drift_root $plan_file $memory_file $session_dir $git_before $diff_before $loop_mode $max_iterations_label)
    let prompt_path = ($iter_dir | path join "prompt.md")
    let stdout_path = ($iter_dir | path join "stdout.txt")
    let stderr_path = ($iter_dir | path join "stderr.txt")
    let final_path = ($iter_dir | path join "final.txt")
    let meta_path = ($iter_dir | path join "meta.json")
    let revive_stdout_path = ($iter_dir | path join "revive_stdout.txt")
    let revive_stderr_path = ($iter_dir | path join "revive_stderr.txt")

    let invocation = (build_backend_command $backend $repo_root $prompt_text $final_path $model $all_backend_args)

    if $dry_run {
      let pretty = ([ $invocation.cmd ...$invocation.args ] | to json --raw)
      print $"dry-run iteration=($iteration) command=($pretty)"
      $iteration = $iteration + 1
      continue
    }

    print $"iteration=($iteration) running revive-supreme..."
    let revive_result = (run_logged_external "nu" [$revive_script] $revive_stdout_path $revive_stderr_path)

    if $revive_result.exit_code != 0 {
      error make { msg: $"revive-supreme/scripts/revive-supreme.nu failed on iteration ($iteration). See ($iter_dir)." }
    }

    $prompt_text | save --raw $prompt_path

    print $"iteration=($iteration) backend=($backend) running..."

    let result = (run_logged_external $invocation.cmd $invocation.args $stdout_path $stderr_path)

    if not ($final_path | path exists) {
      $result.stdout | save --raw $final_path
    }

    let final_text = (open --raw $final_path)
    let loop_status = (parse_loop_status $final_text)
    let git_after = (git_capture $repo_root "status" "--short")
    let diff_after = (git_capture $repo_root "diff" "--stat")

    write_iteration_metadata $meta_path $backend $invocation.cmd $invocation.args $result.exit_code $revive_result.exit_code $loop_status $git_before $git_after $diff_before $diff_after

    print $"iteration=($iteration) exit=($result.exit_code) status=($loop_status)"

    if $result.exit_code != 0 and not $continue_on_error {
      error make { msg: $"Backend command failed on iteration ($iteration). See ($iter_dir)." }
    }

    if $loop_status == "done" {
      print $"loop finished by agent on iteration ($iteration)"
      break
    }

    if $delay_sec > 0 {
      sleep (([$delay_sec "sec"] | str join) | into duration)
    }

    $iteration = $iteration + 1
  }
}
