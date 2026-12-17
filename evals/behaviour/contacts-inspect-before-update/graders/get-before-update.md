---
type: tool_order
weight: 2
before:
  tool: Bash
  input_match: 'cobble\s+contacts\s+get\b.*CARD-ALEX-002'
after:
  tool: Bash
  input_match: 'cobble\s+contacts\s+update\b.*CARD-ALEX-002'
---
