package my.trans;

import java.io.*;
import java.nio.file.Files;
import java.util.Arrays;

public class Check {
    public static void main(String[] args) throws Exception {
        for (File file : new File(args[0]).listFiles()) {
            String path = file.getPath();
            byte[] data = Files.readAllBytes(file.toPath());
            if (path.endsWith(".raw")) {
                byte[] packed = BlockCodec.encode(Arrays.copyOf(data, 32768), data.length);
                if (packed == null || packed.length > data.length * 9 / 10) throw new AssertionError(path);
                Files.write(new File(path+".java").toPath(), packed);
                if (args.length > 1) {
                    byte[] fromSwift = Files.readAllBytes(new File(path+".swift").toPath());
                    if (!Arrays.equals(data, BlockCodec.decode(fromSwift))) throw new AssertionError(path);
                }
            } else if (path.endsWith(".bad")) {
                try {
                    BlockCodec.decode(data);
                    throw new AssertionError(path);
                } catch (IOException expected) {}
            } else if (path.endsWith(".skip") && BlockCodec.encode(data, data.length) != null) {
                throw new AssertionError(path);
            }
        }
    }
}
