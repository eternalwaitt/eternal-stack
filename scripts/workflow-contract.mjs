#!/usr/bin/env node
import { readFileSync } from "node:fs";
import { argValue } from "./lib/cli-args.mjs";
import { readStdinJson } from "./lib/read-stdin.mjs";
import {
  resolveWorkflowOptions,
  validateWorkflowContract,

} from "./lib/workflow-contract.mjs";

const [command = "help", ...args] = process.argv.slice(2);
const value = (flag, fallback = "") => argValue(args, flag, fallback);

function inputJson() {
  const file = value("--file");
  if (file) return JSON.parse(readFileSync(file, "utf8"));
  return readStdinJson({
    emptyValue: null,
    onInvalidJson: (error) => { throw new Error(`invalid JSON: ${error.message}`); },
    onReadError: (error) => { throw new Error(`cannot read JSON: ${error.message}`); },
  });
}

try {
  if (command === "resolve") {
    const values = {};
    for (let i = 0; i < args.length; i++) {
      const [flag, inline] = args[i].split(/=(.*)/s, 2);
      if (!['--intent','--scope','--risk','--work-kind','--budget-cap','--authorized-budget'].includes(flag)) throw Error('unknown option: ' + flag);
      const arg = inline ?? args[++i];
      if (!arg || arg.startsWith('--') || Object.hasOwn(values, flag.slice(2))) throw Error('expected one value for ' + flag);
      values[flag.slice(2)] = arg;
    }
    const contract = resolveWorkflowOptions(values);
    process.stdout.write(`${JSON.stringify(contract, null, 2)}\n`);
  } else if (command === "validate") {
    const contract = validateWorkflowContract(inputJson());
    process.stdout.write(`${JSON.stringify(contract, null, 2)}\n`);
  } else {
    console.error("usage: workflow-contract.mjs resolve --intent build|fix|explain|review|ship --scope contained|coupled|broad --risk low|high [--work-kind trivial|substantive] [--authorized-budget JSON] [--budget-cap JSON] | validate [--file <path>]");
    process.exit(2);
  }
} catch (error) {
  console.error(error instanceof Error ? error.message : String(error));
  process.exit(2);
}
