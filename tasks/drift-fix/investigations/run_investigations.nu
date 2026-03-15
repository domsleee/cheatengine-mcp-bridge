#!/usr/bin/env nu

def script_dir [] {
  if "FILE_PWD" in ($env | columns) { $env.FILE_PWD } else { $env.PWD }
}

def require_command [cmd: string] {
  if ((which $cmd) | is-empty) {
    error make { msg: $"Required command not found in PATH: ($cmd)" }
  }
}

def now_stamp [] {
  date now | format date "%Y%m%d-%H%M%S"
}

def ensure_dir [path: string] {
  if not ($path | path exists) {
    mkdir $path
  }
}

def get_common_args [repo_root: string, output_file: string, model: string] {
  mut args = [
    "exec"
    "--dangerously-bypass-approvals-and-sandbox"
    "--cd"
    $repo_root
    "--color"
    "never"
    "--output-last-message"
    $output_file
  ]

  if ($model | str trim) != "" {
    $args = ($args | append ["--model" $model])
  }

  $args
}

def get_linked_investigations [root: string, file_path: string] {
  let base = ($file_path | path basename)
  let matches = (open --raw $file_path | parse -r '(?<ref>(?:\d+-[A-Za-z0-9._-]+\.md|99-next-steps\.md))')

  if ($matches | is-empty) {
    []
  } else {
    $matches
    | get ref
    | uniq
    | where {|ref| ($ref != $base) and (($root | path join $ref) | path exists) }
  }
}

def build_investigation_prompt [relative_path: string, iteration: int, total_iterations: int, linked_investigations: list<string>] {
  let link_lines = if ($linked_investigations | is-empty) {
    []
  } else {
    [
      ""
      "Linked investigations referenced by this file:"
    ] | append ($linked_investigations | each {|link| $"- tasks/drift-fix/investigations/($link)" })
  }

  (
  [
    "You are running one bounded investigation in this repository."
    ""
    $"Investigation file: ($relative_path)"
    $"Iteration: ($iteration) of ($total_iterations)"
    ""
    "Instructions:"
    "- Read the investigation file first."
    "- Read only the minimum extra code, docs, and live CE state needed to answer it."
    "- Update the same investigation file in place."
    ""
    "Required updates inside the file:"
    "- keep all section headings intact"
    "- check completed items in # Todo"
    "- write concrete evidence under # Results"
    "- write the current answer under # Conclusion"
    "- write the remaining open items under # Next Questions"
    "- if blocked, say exactly what blocked progress"
    ""
    "Guardrails:"
    "- do not broaden scope beyond this investigation"
    "- do not rewrite unrelated docs unless needed to capture a concrete finding"
    "- do not edit the acceptance contract unless the investigation proves the contract itself is wrong"
    "- use live CE checks when runtime confirmation is clearly needed"
  ] | append $link_lines | append [
    ""
    "Anchor docs:"
    "- tasks/drift-fix/docs/acceptance_criteria.md"
    "- tasks/drift-fix/docs/goal_and_branch.md"
    "- tasks/drift-fix/docs/system_map.md"
    "- tasks/drift-fix/docs/game_runtime_model.md"
    "- tasks/drift-fix/docs/tas_state_map.md"
  ]) | str join (char nl)
}

def build_final_prompt [relative_paths: list<string>, final_relative: string] {
  let investigation_list = ($relative_paths | each {|path| $"- ($path)" } | str join (char nl))

  [
    "You are running the final synthesis pass for the drift investigations."
    ""
    "Read these completed investigation files first:"
    $investigation_list
    ""
    "Then update this file in place:"
    $"- ($final_relative)"
    ""
    "Required updates inside the file:"
    "- keep all section headings intact"
    "- check completed items in # Todo"
    "- summarize the strongest resolved facts under # Results"
    "- write an ordered, concrete next-step plan under # Conclusion"
    "- keep only real remaining unknowns under # Next Questions"
    ""
    "Guardrails:"
    "- base the synthesis on the numbered investigation files, not on vague repo memory"
    "- use tasks/drift-fix/docs/acceptance_criteria.md as the success contract"
    "- use tasks/drift-fix/docs/goal_and_branch.md as the current-branch reference"
    "- do not rewrite unrelated docs in this synthesis pass unless absolutely necessary"
  ] | str join (char nl)
}

def get_investigations [root: string] {
  ls $root
  | where type == file
  | each {|row|
      let base = ($row.name | path basename)
      let is_match = (($base =~ '^\d+-.*\.md$') and ($base != "99-next-steps.md"))
      if $is_match {
        {
          path: $row.name
          base: $base
          stem: (($base | path parse).stem)
          order: (($base | split row "-" | first) | into int)
        }
      }
    }
  | compact
  | sort-by order
}

def run_codex [
  codex_command: string,
  args: list<string>,
  prompt: string,
  label: string,
  continue_on_error: bool,
] {
  let result = (do { run-external $codex_command ...$args $prompt } | complete)

  if $result.exit_code != 0 {
    let stderr_text = ($result.stderr | str trim)
    let suffix = if $stderr_text == "" { "" } else { $": ($stderr_text)" }
    let message = $"Codex failed for ($label) with exit code ($result.exit_code)($suffix)"

    if $continue_on_error {
      print --stderr $message
    } else {
      error make { msg: $message }
    }
  }
}

def main [
  --codex-command(-c): string = "codex",
  --model(-m): string = "",
  --iterations(-n): int = 1,
  --dry-run,
  --continue-on-error,
] {
  if $iterations < 1 {
    error make { msg: "--iterations must be at least 1" }
  }

  require_command $codex_command

  let root = (script_dir | path expand)
  let repo_root = ($root | path join ".." ".." ".." | path expand)
  let logs_root = ($root | path join "logs" (now_stamp))
  ensure_dir $logs_root

  let investigations = (get_investigations $root)
  if ($investigations | is-empty) {
    error make { msg: $"No numbered investigation files were found in ($root)" }
  }

  let final_file = ($root | path join "99-next-steps.md")
  if not ($final_file | path exists) {
    error make { msg: $"Missing synthesis file: ($final_file)" }
  }

  mut relative_paths = []

  for iteration in 1..$iterations {
    let iteration_label = ($iteration | fill --alignment right --width 2 --character '0')
    let iteration_logs_root = ($logs_root | path join $"iteration-($iteration_label)")
    ensure_dir $iteration_logs_root

    for file in $investigations {
      let relative_path = $"tasks/drift-fix/investigations/($file.base)"
      if $iteration == 1 {
        $relative_paths = ($relative_paths | append [$relative_path])
      }

      let output_file = ($iteration_logs_root | path join $"($file.stem).last.txt")
      let linked_investigations = (get_linked_investigations $root $file.path)
      let prompt = (build_investigation_prompt $relative_path $iteration $iterations $linked_investigations)
      let args = (get_common_args $repo_root $output_file $model)

      print $"==> Iteration ($iteration)/($iterations): running investigation ($relative_path)"
      if $dry_run {
        print $"($codex_command) ($args | str join ' ') <prompt omitted>"
      } else {
        run_codex $codex_command $args $prompt $relative_path $continue_on_error
      }
    }
  }

  let final_relative = "tasks/drift-fix/investigations/99-next-steps.md"
  let final_output = ($logs_root | path join "99-next-steps.last.txt")
  let final_prompt = (build_final_prompt $relative_paths $final_relative)
  let final_args = (get_common_args $repo_root $final_output $model)

  print $"==> Running final synthesis ($final_relative)"
  if $dry_run {
    print $"($codex_command) ($final_args | str join ' ') <prompt omitted>"
  } else {
    run_codex $codex_command $final_args $final_prompt $final_relative false
  }
}
