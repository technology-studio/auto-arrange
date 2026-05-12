#!/usr/bin/env bun

import yargs from "yargs";
import { hideBin } from "yargs/helpers";
import { save } from "./save";
import { restore } from "./restore";

const sharedOpts = {
  wid: {
    type: "number" as const,
    description: "Only operate on a specific window by CG window ID",
  },
  debug: {
    type: "boolean" as const,
    default: false,
    description: "Verbose timing/matching/space-switch logs",
  },
};

yargs(hideBin(process.argv))
  .command("save", "Save current window layout", sharedOpts, async (argv) => {
    await save({ filterWid: argv.wid as number | undefined, debug: !!argv.debug });
  })
  .command("restore", "Restore saved window layout", sharedOpts, async (argv) => {
    await restore({ filterWid: argv.wid as number | undefined, debug: !!argv.debug });
  })
  .demandCommand(1, "Please specify a command: save or restore")
  .strict()
  .help()
  .parse();
