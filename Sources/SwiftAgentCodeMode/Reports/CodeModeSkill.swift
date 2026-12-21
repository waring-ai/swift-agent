import Foundation
import SwiftAgent

/// The skill an agent is offered while Code Mode is on, teaching it to reach tools through the meta-tools and OCaml
/// scripts rather than calling each tool directly.
enum CodeModeSkill {
    static let id = "code-mode"

    static let name = "Code Mode"

    static func skill(_ names: CodeModeToolNames) -> AgentSkill {
        AgentSkill(id: id, name: name, description: description(names), instructions: instructions(names))
    }

    static func description(_ names: CodeModeToolNames) -> String {
        """
        Use when calling tools while Code Mode is on, and you are offered \(names.searchTools), \(names.describeTools), \
        \(names.runOCaml) and \(names.inspectRun) instead of each tool. Explains how to find tools, read their OCaml \
        signatures, and write scripts that call them.
        """
    }

    static func instructions(_ names: CodeModeToolNames) -> String {
        #"""
        Code Mode is on. Instead of listing every tool, you are offered four meta-tools, and you reach the other tools \#
        by writing a short OCaml script that calls them.

        | Tool | Use it to |
        | --- | --- |
        | `\#(names.searchTools)` | Find tools by keyword. Returns OCaml functions such as `Github.search_issues`. |
        | `\#(names.describeTools)` | Read the signatures, parameter docs and result types of up to 20 functions. |
        | `\#(names.runOCaml)` | Run a script that calls the tools and get back what it printed. |
        | `\#(names.inspectRun)` | See a past run in full: script, bindings, output, and every call's arguments and result. |

        Load task skills when their descriptions match the work. They may name tools by their direct names, even \#
        though those tools are reachable only from scripts in Code Mode. For a qualified name like \#
        `jeq__list_graphs`, pass it to `\#(names.describeTools)`. For a provider and bare name like Jeq's `list_graphs`, \#
        use the provider list in `\#(names.runOCaml)` and search for the tool, or describe the provider's module. \#
        Use the returned OCaml signature and follow the task skill's workflow and constraints.

        ## Workflow

        1. **Find the provider.** `\#(names.runOCaml)`'s description lists the services, MCP servers, integrations and \#
        apps you can reach, with their OCaml modules.
        2. **Find the tools.** Call `\#(names.searchTools)` with one or two keywords, such as `{"query": "issue"}`. \#
        Results matching every word rank first. An empty query lists every module.
        3. **Read the signatures.** Call `\#(names.describeTools)` with `names`: `Module.function` names, qualified \#
        tool names such as `github__search_issues`, or a module name for all of its functions. Do this before every \#
        script: it shows which labels are required, which are optional, and the record types each function returns.
        4. **Run one script that does the whole job.** Call `\#(names.runOCaml)` with `code` (and `timeout_seconds`, \#
        60 by default, 300 at most). Chain calls, filter and join their results in the script, and print only what \#
        you need, rather than running one script per tool call.
        5. **Check what happened.** Call `\#(names.inspectRun)` with `{"run_id": "last"}` to see every call a run made, \#
        or add `"call": N` for one call's complete result when the run's output was cut short.

        ## Writing scripts

        - **Calling a tool.** Each provider is a module of typed functions. Required parameters are labelled \#
        (`~query`), optional ones are `?`-labelled, and every call ends with `()`: \#
        `Github.search_issues ~query:"crash" ~limit:5 ()`.
        - **Optional values.** Pass an optional parameter as `~limit:5`, or forward an option with `?limit`. A required \#
        parameter typed as an option takes `~filter:None` for JSON null or `~filter:(Some value)`.
        - **Typed results.** A function whose signature returns a record gives you that record: read fields directly \#
        (`issue.title`, `List.map (fun l -> l.name) issue.labels`). Optional fields are options, arrays are lists, \#
        and maps are `(string * _) list`. A misspelt field is a compile error.
        - **JSON results.** Functions returning `Yojson.Safe.t` are read with `Yojson.Safe.Util`: \#
        `open Yojson.Safe.Util`, then `member "items" r |> to_list`, `to_string`, `to_int`, `to_string_option`. \#
        Print a whole value with `Yojson.Safe.to_string`.
        - **Numbers.** `int` is 32-bit here, so integers are `float` unless their range fits; use `Printf.printf "%.0f"` \#
        for ids.
        - **Concurrent calls.** `Portal.all [(name, args); ...]` calls tools by qualified name at the same time and returns \#
        JSON in order. Decode it with the `<type>_of_yojson` function `\#(names.describeTools)` names, such as \#
        `List.map Github.get_issue_result_of_yojson`.
        - **Failures.** A failed tool raises `Portal.Tool_error message`; catch it with \#
        `try ... with Portal.Tool_error e -> ...`. `Portal.try_call` and `Portal.all_results` return `result` values instead.
        - **Output.** Print with `print_endline` or `Printf.printf`. Top-level `let` bindings are shown too, with \#
        their types and values, so `let answer = ...` is often all you need.

        Module, function and field names below are examples; use the ones `\#(names.describeTools)` shows.

        ```ocaml
        open Yojson.Safe.Util

        let open_crashes =
          Github.search_issues ~query:"repo:acme/app is:open label:crash" ~limit:20 ()
          |> member "items" |> to_list

        let () =
          List.iter
            (fun issue ->
              Printf.printf "#%.0f %s\n"
                (issue |> member "number" |> to_number)
                (issue |> member "title" |> to_string))
            open_crashes
        ```

        ```ocaml
        let details =
          Portal.all_results
            (List.map (fun n -> ("github__get_issue", `Assoc [ ("number", `Int n) ])) [ 12; 15; 18 ])

        let () =
          List.iteri
            (fun i outcome ->
              match outcome with
              | Ok issue -> print_endline (Yojson.Safe.Util.(issue |> member "title" |> to_string))
              | Error message -> Printf.printf "call %d failed: %s\n" (i + 1) message)
            details
        ```

        ## Things to know

        - **Nothing runs until the whole script type-checks.** A compiler error means no tool was called; fix the line it \#
        marks and run again.
        - **Calls made before a failure have taken effect.** Before rerunning a script that creates, edits or deletes \#
        anything, check `\#(names.inspectRun)` so you don't repeat a change.
        - **Each run starts fresh.** Nothing carries over between runs, so fetch what you need again or paste values \#
        into the next script.
        - **Limits.** Only Stdlib, Yojson and Portal are available: no files, network or processes. A run makes at most \#
        8 tool calls at a time and must finish within its timeout.
        - **Missing tools.** A tool that search doesn't find isn't available to you from scripts: it may be offered \#
        to you directly, or this agent may not be allowed to reach it.
        """#
    }
}
