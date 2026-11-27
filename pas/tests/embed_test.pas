{ pjaembed alone, as a FreePascal program that embeds PJA uses it (ytool):
  each file through pja_compress and pja_decompress, back byte for byte, a
  file PJA does not take saying so. Its uses name no other PJA unit, so the
  ones the codec finds at run time (pjav7, JPEG 2000's modes) must come
  with pjaembed: without them a JPEG gave Codec(NoRoundTrip).

    embed_test <file>...

  Prints "N of M files taken: X -> Y bytes as .pja", the line libpja's
  test (pas/lib/test_lib.c) prints for the same files: .github/test.sh
  checks that the two are the same. }
program embed_test;

{$mode objfpc}{$H+}

uses
  {$ifdef unix}cthreads,{$endif}
  Classes, SysUtils, pjaembed;

var
  a, taken, total, failures: Integer;
  bytesIn, outBytes: Int64;
  data: TBytes;
  f: TFileStream;
  p, back: PByte;
  pn, bn: SizeUInt;
  r: LongInt;
begin
  taken := 0; total := 0; failures := 0; bytesIn := 0; outBytes := 0;
  for a := 1 to ParamCount do begin
    f := TFileStream.Create(ParamStr(a), fmOpenRead or fmShareDenyWrite);
    try
      SetLength(data, f.Size);
      if Length(data) > 0 then f.ReadBuffer(data[0], Length(data));
    finally
      f.Free;
    end;
    Inc(total);
    p := nil; pn := 0;
    r := pja_compress(PByte(data), Length(data), @p, @pn, 2);
    if r = PJA_OK then begin
      Inc(taken); Inc(bytesIn, Length(data)); Inc(outBytes, pn);
      back := nil; bn := 0;
      r := pja_decompress(p, pn, @back, @bn, 0, 2);
      if (r <> PJA_OK) or (bn <> SizeUInt(Length(data))) or
         ((bn > 0) and not CompareMem(back, PByte(data), bn)) then begin
        WriteLn('FAIL: ', ParamStr(a), ' does not come back (', r, ')');
        Inc(failures);
      end;
      pja_free(back);
    end else if r <> PJA_E_NOT_TAKEN then begin
      WriteLn('FAIL: ', ParamStr(a), ': pja_compress ', r);
      Inc(failures);
    end;
    pja_free(p);
  end;
  WriteLn(pja_version);
  WriteLn(taken, ' of ', total, ' files taken: ', bytesIn, ' -> ', outBytes, ' bytes as .pja');
  if failures > 0 then Halt(1);
end.
