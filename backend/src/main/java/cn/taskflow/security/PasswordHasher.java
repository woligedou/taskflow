package cn.taskflow.security;

import com.password4j.BcryptFunction;
import com.password4j.Password;

public final class PasswordHasher {
    private static final BcryptFunction BCRYPT = BcryptFunction.getInstance(12);
    private static final String DUMMY_HASH =
            Password.hash("taskflow-invalid-account-check").with(BCRYPT).getResult();

    private PasswordHasher() {
    }

    public static String hash(String password) {
        return Password.hash(password).with(BCRYPT).getResult();
    }

    public static boolean verify(String password, String hash) {
        try {
            return Password.check(password, hash).with(BCRYPT);
        } catch (RuntimeException exception) {
            return false;
        }
    }

    public static void verifyUnknownAccount(String password) {
        Password.check(password, DUMMY_HASH).with(BCRYPT);
    }
}
