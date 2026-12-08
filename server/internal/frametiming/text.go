package frametiming

import (
	"context"

	"marquee/internal/encode"
	"marquee/internal/i18n"
)

// texts are the English texts this package keeps in the database (a file's timing_error, a
// repair's error), for Describe to show in each person's language (USER-24).
var texts = []string{
	i18n.K("Frames are timed in decode order ({count} of the first {total} out of order)"),
	i18n.K("the file is no longer in the library"),
	i18n.K("only MP4 and MOV files can be repaired"),
	i18n.K("the media trash isn't available"),
	i18n.K("the file can't be read: {error}"),
	i18n.K("couldn't work out the frame order: {error}"),
	i18n.K("the file's layout isn't one that can be repaired"),
	i18n.K("the repaired copy failed its check, so the file was left as it was: {error}"),
	i18n.K("couldn't move the original to the media trash: {error}"),
	i18n.K("Marquee couldn't move the file to the trash: {error}"),
	i18n.K("it doesn't decode at {seconds}s: {error}"),
	i18n.K("it doesn't decode anywhere"),
	i18n.K("two frames have the same time, so their order can't be worked out"),
	i18n.K("no video frames"),
	i18n.K("the decoded frames don't match the file's samples"),
	i18n.K("{decoded} of {total} frames decoded, so their order can't be worked out"),
	i18n.K("{frames} frames for {samples} samples"),
	i18n.K("the frame order doesn't match the samples"),
	i18n.K("a frame is shown too long after it's decoded"),
	i18n.K("not an MP4 file that can be repaired"),
}

// Describe is a frame timing error or a repair's error, kept in English, in ctx's language.
func Describe(ctx context.Context, s string) string { return encode.Reword(ctx, s, texts) }
