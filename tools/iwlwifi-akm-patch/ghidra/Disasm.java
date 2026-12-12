// Print the ARC instruction listing for a range. Args: <startHex> <lenBytes>.
// Disassembles first if needed. Run as -postScript.
import ghidra.app.script.GhidraScript;
import ghidra.app.cmd.disassemble.DisassembleCommand;
import ghidra.program.model.address.Address;
import ghidra.program.model.address.AddressSet;
import ghidra.program.model.listing.Instruction;
import ghidra.program.model.listing.InstructionIterator;

public class Disasm extends GhidraScript {
    public void run() throws Exception {
        String[] a = getScriptArgs();
        long start = Long.decode(a[0]);
        long len = Long.decode(a[1]);
        Address s = toAddr(start), e = toAddr(start + len - 1);
        new DisassembleCommand(new AddressSet(s, e), null, true).applyTo(currentProgram, monitor);
        StringBuilder sb = new StringBuilder("\n@@@ listing " + s + ".." + e + "\n");
        InstructionIterator it = currentProgram.getListing().getInstructions(new AddressSet(s, e), true);
        while (it.hasNext()) {
            Instruction ins = it.next();
            StringBuilder bytes = new StringBuilder();
            try { for (byte b : ins.getBytes()) bytes.append(String.format("%02x", b)); }
            catch (Exception ex) { bytes.append("??"); }
            sb.append(String.format("%s  %-12s  %s%n", ins.getAddress(), bytes, ins.toString()));
        }
        println(sb.toString());
    }
}
