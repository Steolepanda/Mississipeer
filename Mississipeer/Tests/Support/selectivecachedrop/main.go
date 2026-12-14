package main

import (
	"fmt"
	"os"
	"path"
	"path/filepath"
	"strings"

	"github.com/syncthing/syncthing/internal/db/sqlite"
	"github.com/syncthing/syncthing/lib/protocol"
)

func main() {
	if len(os.Args) != 8 {
		fail("arguments")
	}
	indexRoot, scratchRoot, folderID, sourceIDText, selectedPath, retainedPath := os.Args[1], os.Args[2], os.Args[3], os.Args[4], os.Args[5], os.Args[6]
	if os.Args[7] != "true" && os.Args[7] != "false" {
		fail("highest-sequence-argument")
	}
	requireHighest := os.Args[7] == "true"
	if reason := privateReceiverIndexFailure(scratchRoot, indexRoot); reason != "" {
		fail("private-root-" + reason)
	}
	if !validFolderID(folderID) {
		fail("folder-id-guard")
	}
	if !validRelativePath(selectedPath) {
		fail("selected-relative-path-guard")
	}
	if !validRelativePath(retainedPath) {
		fail("retained-relative-path-guard")
	}
	if selectedPath == retainedPath {
		fail("distinct-relative-path-guard")
	}
	sourceID, err := protocol.DeviceIDFromString(sourceIDText)
	if err != nil || sourceID == protocol.LocalDeviceID {
		fail("source-device-id-guard")
	}

	database, err := sqlite.Open(indexRoot)
	if err != nil {
		fail("open-index")
	}
	defer database.Close()
	localIndexIDBefore, err := database.GetIndexID(folderID, protocol.LocalDeviceID)
	if err != nil {
		fail("local-index-id-before-drop")
	}
	sourceIndexIDBefore, err := database.GetIndexID(folderID, sourceID)
	if err != nil {
		fail("source-index-id-before-drop")
	}
	localSequenceBefore, err := database.GetDeviceSequence(folderID, protocol.LocalDeviceID)
	if err != nil {
		fail("local-index-sequence-before-drop")
	}
	sourceSequenceBefore, err := database.GetDeviceSequence(folderID, sourceID)
	if err != nil {
		fail("source-index-sequence-before-drop")
	}

	selectedLocalBefore, selectedExists, err := database.GetDeviceFile(folderID, protocol.LocalDeviceID, selectedPath)
	if err != nil || !selectedExists || selectedLocalBefore.Name != selectedPath || selectedLocalBefore.Deleted {
		fail("selected-local-row-before-drop")
	}
	if !selectedLocalBefore.IsIgnored() || !selectedLocalBefore.IsInvalid() {
		fail("selected-local-row-not-stale-ignored")
	}
	if requireHighest {
		files, errFn := database.AllLocalFilesBySequence(folderID, protocol.LocalDeviceID, 0, 0)
		var largestSequence int64
		for file := range files {
			if file.Sequence > largestSequence {
				largestSequence = file.Sequence
			}
		}
		if err := errFn(); err != nil || largestSequence == 0 || selectedLocalBefore.Sequence != largestSequence {
			fail("selected-file-is-not-highest-local-sequence")
		}
	}
	retainedBefore, retainedExists, err := database.GetDeviceFile(folderID, protocol.LocalDeviceID, retainedPath)
	if err != nil || !retainedExists || retainedBefore.Name != retainedPath || retainedBefore.Deleted {
		fail("retained-local-row-before-drop")
	}
	globalBefore, globalBeforeExists, err := database.GetGlobalFile(folderID, selectedPath)
	if err != nil || !globalBeforeExists || globalBefore.Deleted {
		fail("selected-global-row-before-drop")
	}
	if err := database.DropFilesNamed(folderID, protocol.LocalDeviceID, []string{selectedPath}); err != nil {
		fail("drop-local-selected-row")
	}
	_, selectedStillExists, err := database.GetDeviceFile(folderID, protocol.LocalDeviceID, selectedPath)
	if err != nil || selectedStillExists {
		fail("selected-local-row-after-drop")
	}
	retainedAfter, retainedStillExists, err := database.GetDeviceFile(folderID, protocol.LocalDeviceID, retainedPath)
	if err != nil || !retainedStillExists || retainedAfter.Name != retainedPath || retainedAfter.Deleted ||
		retainedAfter.Version.String() != retainedBefore.Version.String() {
		fail("retained-local-row-after-drop")
	}
	globalAfter, globalAfterExists, err := database.GetGlobalFile(folderID, selectedPath)
	if err != nil || !globalAfterExists || globalAfter.Deleted ||
		globalAfter.Version.String() != globalBefore.Version.String() {
		fail("selected-global-row-after-drop")
	}
	localIndexIDAfter, err := database.GetIndexID(folderID, protocol.LocalDeviceID)
	if err != nil {
		fail("local-index-id-after-drop")
	}
	sourceIndexIDAfter, err := database.GetIndexID(folderID, sourceID)
	if err != nil {
		fail("source-index-id-after-drop")
	}
	localSequenceAfter, err := database.GetDeviceSequence(folderID, protocol.LocalDeviceID)
	if err != nil {
		fail("local-index-sequence-after-drop")
	}
	sourceSequenceAfter, err := database.GetDeviceSequence(folderID, sourceID)
	if err != nil {
		fail("source-index-sequence-after-drop")
	}
	if localIndexIDAfter != localIndexIDBefore || sourceIndexIDAfter != sourceIndexIDBefore {
		fail("index-id-changed")
	}
	if localSequenceAfter != localSequenceBefore || sourceSequenceAfter != sourceSequenceBefore {
		fail("indexids-sequence-changed")
	}

	fmt.Printf("selectedLocalBefore=true; selectedLocalIgnored=true; selectedLocalAfter=false; selectedWasHighest=%t; retainedLocalBefore=true; retainedLocalAfter=true; retainedVersionUnchanged=true; selectedGlobalPresent=true; selectedGlobalDeleted=%t; localIndexIDUnchanged=true; sourceIndexIDUnchanged=true; localIndexidsSequenceUnchanged=true; sourceIndexidsSequenceUnchanged=true\n", requireHighest, globalAfter.Deleted)
}

func privateReceiverIndexFailure(scratchRoot, indexRoot string) string {
	root, err := filepath.Abs(scratchRoot)
	if err != nil {
		return "scratch-root-absolute"
	}
	canonicalRoot, err := filepath.EvalSymlinks(root)
	if err != nil {
		return "scratch-root-canonical"
	}
	index, err := filepath.Abs(indexRoot)
	if err != nil {
		return "index-root-absolute"
	}
	canonicalIndex, err := filepath.EvalSymlinks(index)
	if err != nil {
		return "index-root-canonical"
	}
	relative, err := filepath.Rel(canonicalRoot, canonicalIndex)
	if err != nil || relative != filepath.Join("receiver-peer", "home", "index-v2") {
		return "receiver-index-location"
	}
	indexInfo, err := os.Lstat(canonicalIndex)
	if err != nil || !indexInfo.IsDir() || indexInfo.Mode()&os.ModeSymlink != 0 {
		return "index-directory-type"
	}
	mainInfo, err := os.Lstat(filepath.Join(canonicalIndex, "main.db"))
	if err != nil || !mainInfo.Mode().IsRegular() {
		return "main-db-type"
	}
	return ""
}

func validFolderID(folderID string) bool {
	return folderID != "" && !strings.ContainsAny(folderID, "/\\") && !strings.Contains(folderID, "..")
}

func validRelativePath(relativePath string) bool {
	return relativePath != "" && !path.IsAbs(relativePath) && path.Clean(relativePath) == relativePath &&
		relativePath != "." && relativePath != ".." && !strings.HasPrefix(relativePath, "../") && !strings.Contains(relativePath, "\\")
}

func fail(stage string) {
	fmt.Fprintf(os.Stderr, "selective metadata prototype failure stage=%s\n", stage)
	os.Exit(1)
}
