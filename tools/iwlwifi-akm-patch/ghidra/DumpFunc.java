// Dump the function containing each given address: full decompiled C plus the
// list of callers (functions that reference the entry point). No truncation.
// Args: one or more hex addresses. Run as -postScript on the analyzed program.
import ghidra.app.script.GhidraScript;
import ghidra.app.decompiler.DecompInterface;
import ghidra.app.decompiler.DecompileResults;
import ghidra.app.cmd.disassemble.DisassembleCommand;
import ghidra.program.model.address.Address;
import ghidra.program.model.listing.Function;
import ghidra.program.model.symbol.Reference;
import ghidra.program.model.symbol.ReferenceManager;

public class DumpFunc extends GhidraScript {
    public void run() throws Exception {
        String[] args = getScriptArgs();
        DecompInterface d = new DecompInterface();
        d.openProgram(currentProgram);
        ReferenceManager rm = currentProgram.getReferenceManager();
        for (String s : args) {
            Address at = toAddr(Long.decode(s).longValue());
            Function f = getFunctionContaining(at);
            if (f == null) {
                new DisassembleCommand(at, null, true).applyTo(currentProgram, monitor);
                f = createFunction(at, null);
            }
            if (f == null) { println("### " + s + ": NO FUNCTION"); continue; }
            println("######## " + s + " in " + f.getName()
                    + " [" + f.getEntryPoint() + " .. " + f.getBody().getMaxAddress() + "]");
            println("---- callers ----");
            for (Reference ref : rm.getReferencesTo(f.getEntryPoint())) {
                Function c = getFunctionContaining(ref.getFromAddress());
                println("   from " + ref.getFromAddress()
                        + (c != null ? " (" + c.getName() + ")" : "") + " " + ref.getReferenceType());
            }
            println("---- C ----");
            DecompileResults r = d.decompileFunction(f, 120, monitor);
            if (r != null && r.decompileCompleted()) println(r.getDecompiledFunction().getC());
            else println("### DECOMP FAILED: " + (r != null ? r.getErrorMessage() : "null"));
        }
        d.dispose();
    }
}
