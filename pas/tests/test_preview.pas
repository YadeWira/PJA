{ pja preview (pjapreview): the camera's preview out of a .pja by every
  road the stream can take, and the same bytes each time.

    test_preview <dir> [dir...]

  A file with NAME.want beside it (tests/mkjpg_preview.py) has to give
  exactly that, one without it in such a directory none. In a directory
  without .want files, every road has to give what the .pja stored as it
  is gives (the original's own segments read directly). Each file goes as:
  the .pja that pja a writes (version 6 parts when they pay, else 7), as
  version 7 and as version 5 without parts (the bytes in the raw part:
  before the scans, or after the image), and stored as it is. Then damaged
  .pja files (bytes changed, cut short) must give an answer, never an
  exception. }
program test_preview;
{$I ../pja.inc}
uses {$ifdef UNIX} cthreads, {$endif} SysUtils, Classes, pjablake3, pjaformat, pjacodec, pjapack, pjav7,
  pjapreview;

var cells, failures: Integer;
procedure Check(ok: Boolean; const what: string);
begin
  Inc(cells);
  if not ok then begin Inc(failures); Writeln('  ', what, '  FAIL'); end;
end;

function Same(const x, y: TBytes): Boolean;
begin Result := (Length(x) = Length(y)) and ((Length(x) = 0) or CompareMem(@x[0], @y[0], Length(x))); end;

function ReadAll(const f: string): TBytes; var s: TFileStream;
begin
  s := TFileStream.Create(f, fmOpenRead or fmShareDenyNone);
  try Result := nil; SetLength(Result, s.Size); if s.Size > 0 then s.ReadBuffer(Result[0], s.Size);
  finally s.Free; end;
end;

{ the preview, or nil for none; 'error' in what when it failed otherwise }
function Preview(const pja: TBytes; out what: string): TBytes;
var r: TPreview;
begin
  r := FindPreview(pja, QWord(1) shl 31, 2, Result);
  if r.err = peOk then what := r.text
  else begin
    Result := nil;
    if r.err = peNone then what := 'none' else what := 'error: ' + r.text;
  end;
end;

function Wrapped(const orig, payload: TBytes; stored: Boolean): TBytes;
begin
  Result := nil;
  if not WritePja(payload, Blake3_128(orig), Length(orig), Result, stored).Ok then Result := nil;
end;

procedure Damaged(const name: string; const pja: TBytes);
var k, i, n: Integer; d, jpg: TBytes; r: TPreview; bad: Integer;
begin
  RandSeed := Length(pja);
  bad := 0;
  for k := 1 to 300 do begin
    d := Copy(pja);
    { the descriptor ends past byte 40: damage the stream }
    n := 1 + Random(3);
    for i := 1 to n do
      if Length(d) > 41 then d[41 + Random(Length(d) - 41)] := Random(256);
    if Random(4) = 0 then SetLength(d, 41 + Random(Length(d) - 40));
    try
      r := FindPreview(d, QWord(1) shl 31, 1, jpg);
      if (r.err = peOk) and ((Length(jpg) < 4) or (jpg[0] <> $FF) or (jpg[1] <> $D8)) then Inc(bad);
    except
      on e: Exception do begin
        Inc(bad);
        if bad = 1 then Writeln('  ', name, ' damaged: ', e.ClassName, ': ', e.Message);
      end;
    end;
  end;
  Check(bad = 0, name + ': 300 damaged copies, each an answer (no exception, a JPEG when ok)');
end;

procedure One(const f: string; haveWant: Boolean);
var orig, want, s, pja, got, ref: TBytes; what, w, nm: string; i: Integer;
    roads: array[0..3] of TBytes; names: array[0..3] of string;
begin
  nm := ExtractFileName(f);
  orig := ReadAll(f);
  if not Pack(orig, pja, 2, False, True, '', True).Ok then begin Check(False, nm + ': pja a'); Exit; end;
  roads[0] := pja; names[0] := 'as pja a writes it';
  roads[1] := nil; names[1] := 'version 7 without parts';
  if CompressPjax(orig, s, True, 2, True).Ok then roads[1] := Wrapped(orig, s, False);
  roads[2] := nil; names[2] := 'version 5 without parts';
  if CompressPjax(orig, s, True, 2, False).Ok then roads[2] := Wrapped(orig, s, False);
  roads[3] := Wrapped(orig, orig, True); names[3] := 'stored as it is';
  ref := Preview(roads[3], what);
  if haveWant then begin
    if FileExists(f + '.want') then want := ReadAll(f + '.want') else want := nil;
    Check(Same(ref, want) and (what <> '') and (Copy(what, 1, 5) <> 'error'), nm + ': stored: the wanted preview (' + what + ')');
  end else want := ref;
  for i := 0 to 2 do begin
    if roads[i] = nil then begin Check(False, nm + ': ' + names[i] + ': no stream'); Continue; end;
    got := Preview(roads[i], w);
    Check(Same(got, want) and (w = what), nm + ': ' + names[i] + ': the same (' + w + ')');
  end;
  Damaged(nm, roads[0]);
end;

procedure Cut(const f: string);
var orig, pja, got, want: TBytes; w: string;
begin
  { the scan cut short: a repaired stream (PATCH) or one as bytes, decoded
    whole for its offsets; the EXIF thumbnail is before the cut }
  orig := ReadAll(f);
  orig := Copy(orig, 0, Length(orig) - 300);
  want := ReadAll(f + '.want');
  if not Pack(orig, pja, 2, False, True, '', True).Ok then begin Check(False, f + ' cut: pja a'); Exit; end;
  got := Preview(pja, w);
  Check(Same(got, want), ExtractFileName(f) + ' cut short: the thumbnail still (' + w + ')');
end;

var i: Integer; sr: TSearchRec; dir: string; files: TStringList; haveWant: Boolean;
begin
  cells := 0; failures := 0;
  files := TStringList.Create;
  for i := 1 to ParamCount do begin
    dir := IncludeTrailingPathDelimiter(ParamStr(i));
    files.Clear;
    haveWant := False;
    if FindFirst(dir + '*', faAnyFile, sr) = 0 then begin
      repeat
        if (sr.Attr and faDirectory) = 0 then begin
          if ExtractFileExt(sr.Name) = '.want' then haveWant := True
          else files.Add(dir + sr.Name);
        end;
      until FindNext(sr) <> 0;
      FindClose(sr);
    end;
    files.Sort;
    for dir in files do One(dir, haveWant);
    for dir in files do
      if haveWant and FileExists(dir + '.want') and (Pos('exif', ExtractFileName(dir)) > 0) then Cut(dir);
  end;
  files.Free;
  Writeln(cells, ' cells, ', failures, ' failures');
  if failures > 0 then Halt(1);
end.
