//go:build windows && desktop

package main

import (
	"testing"

	"golang.org/x/sys/windows"
)

// Use in-memory descriptors only. Running the tests must never write a DACL.
func TestWindowsRuntimeGrants(t *testing.T) {
	const user = "(A;OICI;FA;;;SY)"
	const packages = "(A;OICI;FRFX;;;S-1-15-2-1)"
	const restricted = "(A;OICI;FRFX;;;S-1-15-2-2)"
	for _, tc := range []struct {
		name, sddl string
		want       int
		blocked    bool
	}{
		{"missing", user, 2, false},
		{"one", user + packages, 1, false},
		{"ready", user + packages + restricted, 0, false},
		{"inheritOnly", user + packages + "(A;OICIIO;FRFX;;;S-1-15-2-2)", 1, false},
		{"readOnly", user + restricted + "(A;OICI;FR;;;S-1-15-2-1)", 1, false},
		{"deny", "(D;OICI;FX;;;S-1-15-2-2)" + user, 0, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			sd, err := windows.SecurityDescriptorFromString("D:" + tc.sddl)
			if err != nil {
				t.Fatal(err)
			}
			grants, _, err := runtimeGrants(sd)
			if (err != nil) != tc.blocked || len(grants) != tc.want {
				t.Fatal("unexpected runtime grants", len(grants), err)
			}
			for _, g := range grants {
				if g.AccessPermissions != windows.FILE_GENERIC_READ|windows.FILE_GENERIC_EXECUTE || g.AccessMode != windows.GRANT_ACCESS || g.Inheritance != windows.OBJECT_INHERIT_ACE|windows.CONTAINER_INHERIT_ACE {
					t.Fatal("excessive access")
				}
			}
		})
	}
}
