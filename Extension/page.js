// The page reader: runs in the page when Hawkeye asks. Filled in next.
export function read(op, args) {
  return { error: `unknown request ${op}` };
}
