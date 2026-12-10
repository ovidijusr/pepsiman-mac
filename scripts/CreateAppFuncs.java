// Scans 00401000..00410ca2 (Pepsiman app code range) and creates functions for all
// undefined code gaps (skipping 0xCC/0x90 padding), then also processes any explicit addresses.
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.listing.*;
import ghidra.program.model.mem.Memory;

public class CreateAppFuncs extends GhidraScript {
  @Override
  public void run() throws Exception {
    Memory mem = currentProgram.getMemory();
    Listing listing = currentProgram.getListing();
    FunctionManager fm = currentProgram.getFunctionManager();

    long start = 0x00401000L;
    long end   = 0x00410ca2L;
    int created = 0, failed = 0;

    // Pass 1: disassemble & create functions across every undefined non-padding run
    long cur = start;
    while (cur < end && !monitor.isCancelled()) {
      Address a = toAddr(cur);
      Function f = fm.getFunctionContaining(a);
      if (f != null) {
        long next = f.getBody().getMaxAddress().getOffset() + 1;
        cur = Math.max(cur + 1, next);
        continue;
      }
      byte b = mem.getByte(a);
      int ub = b & 0xff;
      if (ub == 0xCC || ub == 0x90 || ub == 0x00) {
        cur++;
        continue;
      }
      // If there's data here (e.g. jump table), skip it
      Data d = listing.getDefinedDataContaining(a);
      if (d != null) {
        cur = Math.max(cur + 1, d.getMaxAddress().getOffset() + 1);
        continue;
      }
      if (listing.getInstructionAt(a) == null) {
        disassemble(a);
      }
      Instruction ins = listing.getInstructionAt(a);
      if (ins == null) {
        cur++;
        continue;
      }
      Function nf = null;
      try { nf = createFunction(a, null); } catch (Exception e) { nf = null; }
      if (nf != null) {
        created++;
        long next = nf.getBody().getMaxAddress().getOffset() + 1;
        cur = Math.max(cur + 1, next);
      } else {
        failed++;
        cur = Math.max(cur + 1, ins.getMaxAddress().getOffset() + 1);
      }
    }

    println(String.format("CreateAppFuncs: created=%d failed=%d", created, failed));
  }
}
