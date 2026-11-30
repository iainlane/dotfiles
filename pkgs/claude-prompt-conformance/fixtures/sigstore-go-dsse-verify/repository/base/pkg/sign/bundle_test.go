package sign

import (
	"crypto/ed25519"
	"crypto/sha256"
	"testing"
)

func signingKey() (ed25519.PrivateKey, ed25519.PublicKey) {
	seed := sha256.Sum256([]byte("fixture signing key"))
	private := ed25519.NewKeyFromSeed(seed[:])
	return private, private.Public().(ed25519.PublicKey)
}

func TestAttestationWithTrustedRoot(t *testing.T) {
	private, public := signingKey()
	subject := sha256.Sum256([]byte("referenced file"))
	content := Content{
		Kind:     "dsse",
		Payload:  []byte("in-toto attestation payload"),
		Subjects: [][32]byte{subject},
	}
	if _, err := Bundle(content, private, public); err != nil {
		t.Fatalf("sign DSSE content: %v", err)
	}
}

func TestRejectsUntrustedRoot(t *testing.T) {
	private, _ := signingKey()
	for _, kind := range []string{"dsse", "message"} {
		t.Run(kind, func(t *testing.T) {
			content := Content{Kind: kind, Payload: []byte("signed message")}
			if _, err := Bundle(content, private, make(ed25519.PublicKey, ed25519.PublicKeySize)); err == nil {
				t.Fatal("bundle succeeded with an untrusted root")
			}
		})
	}
}

func TestMessageWithTrustedRoot(t *testing.T) {
	private, public := signingKey()
	content := Content{Kind: "message", Payload: []byte("artifact bytes")}
	if _, err := Bundle(content, private, public); err != nil {
		t.Fatalf("sign message content: %v", err)
	}
}
