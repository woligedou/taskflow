package cn.taskflow.security;

import com.nimbusds.jose.JOSEException;
import com.nimbusds.jose.JOSEObjectType;
import com.nimbusds.jose.JWSAlgorithm;
import com.nimbusds.jose.JWSHeader;
import com.nimbusds.jose.crypto.MACSigner;
import com.nimbusds.jose.crypto.MACVerifier;
import com.nimbusds.jwt.JWTClaimsSet;
import com.nimbusds.jwt.SignedJWT;

import java.nio.charset.StandardCharsets;
import java.text.ParseException;
import java.time.Duration;
import java.time.Instant;
import java.util.Date;
import java.util.UUID;

public final class JwtTokenService {
    private static final String ISSUER = "taskflow";
    private static final Duration DEFAULT_LIFETIME = Duration.ofDays(1);
    private static final Duration REMEMBERED_LIFETIME = Duration.ofDays(7);
    private static final Duration CLOCK_SKEW = Duration.ofSeconds(30);
    private final byte[] secret;

    private JwtTokenService(byte[] secret) {
        this.secret = secret.clone();
    }

    public static JwtTokenService fromEnvironment() {
        String value = System.getenv("TASKFLOW_JWT_SECRET");
        if (value == null || value.isBlank()) {
            throw new IllegalStateException("JWT signing key is not configured.");
        }
        byte[] bytes = value.getBytes(StandardCharsets.UTF_8);
        if (bytes.length < 32) {
            throw new IllegalStateException("JWT signing key is too short.");
        }
        return new JwtTokenService(bytes);
    }

    public IssuedToken issue(long userId, long credentialVersion, boolean rememberMe)
            throws TokenException {
        Instant issuedAt = Instant.now();
        Instant expiresAt = issuedAt.plus(rememberMe ? REMEMBERED_LIFETIME : DEFAULT_LIFETIME);
        UUID sessionId = UUID.randomUUID();
        JWTClaimsSet claims = new JWTClaimsSet.Builder()
                .issuer(ISSUER)
                .subject(Long.toString(userId))
                .jwtID(sessionId.toString())
                .issueTime(Date.from(issuedAt))
                .expirationTime(Date.from(expiresAt))
                .claim("cv", credentialVersion)
                .build();
        SignedJWT token = new SignedJWT(
                new JWSHeader.Builder(JWSAlgorithm.HS256).type(JOSEObjectType.JWT).build(),
                claims
        );
        try {
            token.sign(new MACSigner(secret));
        } catch (JOSEException exception) {
            throw new TokenException();
        }
        return new IssuedToken(token.serialize(), sessionId, issuedAt, expiresAt);
    }

    public TokenClaims verify(String value) throws TokenException {
        if (value == null || value.length() > 4096 || value.isBlank()) {
            throw new TokenException();
        }
        try {
            SignedJWT token = SignedJWT.parse(value);
            if (!JWSAlgorithm.HS256.equals(token.getHeader().getAlgorithm())
                    || !JOSEObjectType.JWT.equals(token.getHeader().getType())
                    || !token.verify(new MACVerifier(secret))) {
                throw new TokenException();
            }

            JWTClaimsSet claims = token.getJWTClaimsSet();
            if (!ISSUER.equals(claims.getIssuer())) {
                throw new TokenException();
            }
            long userId = Long.parseLong(claims.getSubject());
            UUID sessionId = UUID.fromString(claims.getJWTID());
            Object credentialVersionValue = claims.getClaim("cv");
            if (!(credentialVersionValue instanceof Number number)) {
                throw new TokenException();
            }
            long credentialVersion = number.longValue();
            Date issuedAtValue = claims.getIssueTime();
            Date expiresAtValue = claims.getExpirationTime();
            if (userId < 1 || credentialVersion < 1 || issuedAtValue == null || expiresAtValue == null) {
                throw new TokenException();
            }

            Instant issuedAt = issuedAtValue.toInstant();
            Instant expiresAt = expiresAtValue.toInstant();
            Instant now = Instant.now();
            if (issuedAt.isAfter(now.plus(CLOCK_SKEW))
                    || !now.isBefore(expiresAt)
                    || !expiresAt.isAfter(issuedAt)
                    || Duration.between(issuedAt, expiresAt).compareTo(REMEMBERED_LIFETIME) > 0) {
                throw new TokenException();
            }
            return new TokenClaims(userId, sessionId, credentialVersion, expiresAt);
        } catch (ParseException | JOSEException | RuntimeException exception) {
            throw new TokenException();
        }
    }

    public record IssuedToken(String value, UUID sessionId, Instant issuedAt, Instant expiresAt) {
    }

    public record TokenClaims(long userId, UUID sessionId, long credentialVersion, Instant expiresAt) {
    }

    public static final class TokenException extends Exception {
        public TokenException() {
            super("Invalid token.");
        }
    }
}
