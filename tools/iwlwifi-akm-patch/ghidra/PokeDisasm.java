// Write candidate bytes at an address, (re)disassemble, print the instruction.
// Args: <addrHex> <bytehex...> e.g. 0x14a2a 31087301 . Does not save.
import ghidra.app.script.GhidraScript;
import ghidra.app.cmd.disassemble.DisassembleCommand;
import ghidra.program.model.address.Address;
import ghidra.program.model.address.AddressSet;
import ghidra.program.model.listing.Instruction;

public class PokeDisasm extends GhidraScript {
    public void run() throws Exception {
        String[] a = getScriptArgs();
        Address at = toAddr(Long.decode(a[0]).longValue());
        String hex = a[1];
        byte[] b = new byte[hex.length()/2];
        for (int i=0;i<b.length;i++) b[i]=(byte)Integer.parseInt(hex.substring(2*i,2*i+2),16);
        clearListing(at, at.add(b.length-1));
        setBytes(at, b);
        new DisassembleCommand(new AddressSet(at, at.add(b.length-1)), null, true).applyTo(currentProgram, monitor);
        Instruction ins = getInstructionAt(at);
        println("POKE @" + at + " " + hex + " -> " + (ins!=null?ins.toString():"<none>"));
        if (ins!=null) {
            Address next = ins.getAddress().add(ins.getLength());
            println("   len=" + ins.getLength() + " next=" + next);
        }
    }
}
