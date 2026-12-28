const CombatRequestTxn = @import("combat.zig").CombatRequestTxn;

// Client combat bookkeeping requests that the server does not simulate.
// Acknowledge them so the client does not wait for a response.
