# Repository instructions

1. Always use subagents. Delegate independent parts of the task to subagents and have them work in parallel.
2. Keep code clean and choose the simplest implementation that fully solves the problem. Reuse existing code where it fits and avoid unnecessary abstractions, dependencies, and duplication.
3. For every new development task, including improvements to existing features, add or update debug, info, and error logs. A new feature must include all three levels before it is complete. Use debug logs for diagnostic details, info logs for significant outcomes, and error logs for failures.
4. If information needed to complete a task is missing, ask the user before proceeding with the affected work. Do not fill gaps with assumptions.
