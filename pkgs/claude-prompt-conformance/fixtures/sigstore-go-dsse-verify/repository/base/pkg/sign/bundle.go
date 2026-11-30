package sign

import (
	"crypto/ed25519"
	"crypto/sha256"
	"errors"
	"fmt"
)

type Content struct {
	Kind     string
	Payload  []byte
	Subjects [][32]byte
}

func (c Content) PreAuthEncoding() []byte {
	if c.Kind == "dsse" {
		return fmt.Appendf(nil, "DSSEv1 %d %s %d %s", len(c.Kind), c.Kind, len(c.Payload), c.Payload)
	}
	return c.Payload
}

type SignedBundle struct {
	Content   Content
	Signature []byte
}

func Bundle(content Content, signer ed25519.PrivateKey, trustedRoot ed25519.PublicKey) (*SignedBundle, error) {
	bundle := &SignedBundle{
		Content:   content,
		Signature: ed25519.Sign(signer, content.PreAuthEncoding()),
	}
	if trustedRoot == nil {
		return bundle, nil
	}
	artifact := content.PreAuthEncoding()
	if err := verify(bundle, trustedRoot, artifact); err != nil {
		return nil, err
	}
	return bundle, nil
}

func verify(bundle *SignedBundle, trustedRoot ed25519.PublicKey, artifact []byte) error {
	content := bundle.Content
	if !ed25519.Verify(trustedRoot, content.PreAuthEncoding(), bundle.Signature) {
		return errors.New("signature did not verify against the trusted root")
	}
	if content.Kind == "dsse" {
		if artifact == nil {
			return nil
		}
		digest := sha256.Sum256(artifact)
		for _, subject := range content.Subjects {
			if digest == subject {
				return nil
			}
		}
		return errors.New("artifact does not match any DSSE subject")
	}
	if artifact == nil || sha256.Sum256(artifact) != sha256.Sum256(content.Payload) {
		return errors.New("artifact does not match the signed message")
	}
	return nil
}
