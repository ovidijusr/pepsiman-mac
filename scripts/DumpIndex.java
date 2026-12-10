// Dumps imports+callers, strings+xrefs, call graph edges, and interesting symbols/RTTI
// to <outDir>/{imports,strings,callgraph,symbols}.tsv
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.*;
import ghidra.program.model.listing.*;
import ghidra.program.model.symbol.*;
import java.io.*;
import java.util.*;

public class DumpIndex extends GhidraScript {
  private static String clean(String s) {
    if (s == null) return "";
    return s.replace("\t", " ").replace("\r", "\\r").replace("\n", "\\n");
  }

  @Override
  public void run() throws Exception {
    String outDir = getScriptArgs().length > 0 ? getScriptArgs()[0] : "C:/Users/ovis1/pepsi/out/exe";
    new File(outDir).mkdirs();

    FunctionManager fm = currentProgram.getFunctionManager();
    ReferenceManager rm = currentProgram.getReferenceManager();
    SymbolTable st = currentProgram.getSymbolTable();

    // 1. Imports + callers
    try (PrintWriter pw = new PrintWriter(new FileWriter(outDir + "/imports.tsv"))) {
      pw.println("import_addr\timport_name\tcaller_addr\tcaller_name");
      SymbolIterator extIt = st.getExternalSymbols();
      while (extIt.hasNext() && !monitor.isCancelled()) {
        Symbol sym = extIt.next();
        Address extAddr = sym.getAddress();
        Set<String> seen = new HashSet<>();
        for (Reference ref : rm.getReferencesTo(extAddr)) {
          Address from = ref.getFromAddress();
          // Thunk or direct call
          Function caller = fm.getFunctionContaining(from);
          if (caller != null && caller.isThunk()) {
            for (Reference thunkRef : rm.getReferencesTo(caller.getEntryPoint())) {
              Function realCaller = fm.getFunctionContaining(thunkRef.getFromAddress());
              if (realCaller != null) {
                String key = realCaller.getEntryPoint() + "\t" + realCaller.getName();
                if (seen.add(key)) {
                  pw.println(extAddr + "\t" + clean(sym.getName(true)) + "\t" + key);
                }
              }
            }
          } else if (caller != null) {
            String key = caller.getEntryPoint() + "\t" + caller.getName();
            if (seen.add(key)) {
              pw.println(extAddr + "\t" + clean(sym.getName(true)) + "\t" + key);
            }
          }
        }
        if (seen.isEmpty()) {
          pw.println(extAddr + "\t" + clean(sym.getName(true)) + "\t\t");
        }
      }
    }

    // 2. Defined strings + xrefs
    try (PrintWriter pw = new PrintWriter(new FileWriter(outDir + "/strings.tsv"))) {
      pw.println("str_addr\tvalue\tcallers");
      DataIterator dit = currentProgram.getListing().getDefinedData(true);
      while (dit.hasNext() && !monitor.isCancelled()) {
        Data d = dit.next();
        if (!d.hasStringValue()) continue;
        Object val = d.getValue();
        if (val == null) continue;
        String s = clean(val.toString());
        if (s.length() > 300) s = s.substring(0, 300);
        List<String> callers = new ArrayList<>();
        Set<String> seen = new HashSet<>();
        for (Reference ref : rm.getReferencesTo(d.getMinAddress())) {
          Function f = fm.getFunctionContaining(ref.getFromAddress());
          String c = (f != null) ? (f.getEntryPoint() + ":" + f.getName()) : ("@" + ref.getFromAddress());
          if (seen.add(c)) callers.add(c);
        }
        pw.println(d.getMinAddress() + "\t" + s + "\t" + String.join(",", callers));
      }
    }

    // 3. Call graph edges
    try (PrintWriter pw = new PrintWriter(new FileWriter(outDir + "/callgraph.tsv"))) {
      pw.println("caller_addr\tcaller_name\tcallee_addr\tcallee_name");
      FunctionIterator fit = fm.getFunctions(true);
      while (fit.hasNext() && !monitor.isCancelled()) {
        Function f = fit.next();
        Set<Function> called = f.getCalledFunctions(monitor);
        for (Function c : called) {
          pw.println(f.getEntryPoint() + "\t" + clean(f.getName()) + "\t" + c.getEntryPoint() + "\t" + clean(c.getName(true)));
        }
      }
    }

    // 4. Non-default symbols (vtables, CRuntimeClass, exports, named globals)
    try (PrintWriter pw = new PrintWriter(new FileWriter(outDir + "/symbols.tsv"))) {
      pw.println("addr\tname\tsymbol_type");
      SymbolIterator sit = st.getAllSymbols(true);
      while (sit.hasNext() && !monitor.isCancelled()) {
        Symbol sym = sit.next();
        if (sym.getSource() == SourceType.DEFAULT) continue;
        pw.println(sym.getAddress() + "\t" + clean(sym.getName(true)) + "\t" + sym.getSymbolType());
      }
    }

    println("DumpIndex done -> " + outDir);
  }
}
