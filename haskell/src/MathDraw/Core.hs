-- TeX-style irreducible microkernel facade for MathDraw (Core / Protocol v15).
-- Zero presets, zero defaults, zero syntax sugar, zero Std dependencies.
module MathDraw.Core
  ( -- * Fundamental value types
    Pt2
  , Vec2
  , Pt3
  , Vec3
  , Mat4
  , Plane3D
  , Color (..)
  , Viewport (..)
  , DrawError (..)

    -- * Opaque carrier types
  , Draw
  , Mesh3D
  , Region2
  , Wrapped3D
  , Asset2D
  , PdfDoc
  , Box2D

    -- * Runtime session and lexical scope
  , Session
  , withSession
  , runInSession
  , runMathDraw
  , withScope
  , ScopeExit (..)
  , ResourceRef
  , boxResources
  , meshResource
  , regionResource
  , wrappedResource
  , assetResource
  , pdfDocResource
  , preparedResource
  , drawError

    -- * 3D mesh constructors
  , CylinderSpec (..)
  , SphereSpec (..)
  , ConeSpec (..)
  , ParamGridSpec (..)
  , LoftSpec (..)
  , ExtrudeSpec (..)
  , ProfileRegion (..)
  , Profile2D (..)
  , SweepSpec (..)
  , RevolveSpec (..)
  , MeshImportSpec (..)
  , meshCylinder
  , meshSphere
  , meshCone
  , meshParamSurface
  , meshPolyhedron
  , meshRevolve
  , meshLoft
  , meshRegion
  , meshExtrude
  , meshSweep
  , meshImport

    -- * 2D regularized regions
  , FillRule (..)
  , RegionOp (..)
  , PointClass (..)
  , Field2Spec (..)
  , regionFromPath
  , regionFromAsset
  , regionFromField
  , regionBool
  , regionComponents
  , regionSign
  , regionSignedDistance

    -- * 3D mesh transforms, attributes and spatial operators
  , GeometrySolver (..)
  , BoolOp (..)
  , BoolSpec (..)
  , PlaneCutSpec (..)
  , ImplicitCutSpec (..)
  , Cutter (..)
  , SplitSpec (..)
  , SplitResult (..)
  , meshTransform
  , meshInstanced
  , meshSetVertexColors
  , Field3Spec (..)
  , FieldBoundaryMode (..)
  , SdfSignMode (..)
  , meshUpdateVertices
  , meshFromField3D
  , meshFromImplicit
  , meshSignedDistance3D
  , meshSignedField3D
  , meshSplit
  , meshBool
  , meshProject

    -- * Spatial intersections and geometric queries
  , SceneMeasure (..)
  , Curve3D (..)
  , ImplicitEq (..)
  , SsiSpec (..)
  , SsiBackend (..)
  , SsiCompleteness (..)
  , SsiResult (..)
  , intersectSurfaces
  , intersectCurveSurface
  , meshBounds
  , projectPoint
  , measureScene

    -- * 2D assets, text runs, import and pure accessors
  , AssetImportKind (..)
  , FormulaBackend (..)
  , AssetFlattenSpec (..)
  , FontSource (..)
  , FontSpec (..)
  , TextDirection (..)
  , ShapingSpec (..)
  , TextSpec (..)
  , TextMetrics (..)
  , TextAlign (..)
  , WrapAlgorithm (..)
  , ParagraphSpec (..)
  , ParagraphMetrics (..)
  , WrappedLine (..)
  , WrappedText (..)
  , GlyphId
  , GlyphRun
  , GlyphTransform (..)
  , PositionedGlyph (..)
  , TextMapping (..)
  , PositionedRunSpec (..)
  , PathCmd (..)
  , Path2DItem (..)
  , PixelFormat (..)
  , PixelSpec (..)
  , assetImport
  , pdfDocOpen
  , pdfDocPage
  , assetFormula
  , shapeText
  , wrapText
  , wrappedTextResources
  , glyphRunFromPositioned
  , glyphRunMetrics
  , glyphRunItems
  , glyphRunResource
  , assetGlyphRun
  , glyphOutline
  , glyphRunOutlines
  , assetPath
  , assetSvgPath
  , assetPixels
  , assetSizePt
  , pdfDocPageCount

    -- * Surface UV wrapping and unwrapping
  , UVRect (..)
  , WrapSpec (..)
  , WrapBack (..)
  , WrapStyle (..)
  , WrapSource (..)
  , UVItem (..)
  , UVView (..)
  , wrapOnto
  , unwrapUV

    -- * Pure scene assembly, view specification and 2D box layout
  , LineJoin (..)
  , LineCap (..)
  , StrokeStyle (..)
  , HiddenStroke (..)
  , TransparencyMode (..)
  , ShadingMode (..)
  , MeshEdge (..)
  , MaterialSpec (..)
  , SilhouetteSpec (..)
  , LightingSpec (..)
  , CameraSpec (..)
  , LineVisibility (..)
  , FogSpec (..)
  , RenderSpec (..)
  , ViewSpec (..)
  , ConeAlign (..)
  , MarkerKind (..)
  , CurveMarker (..)
  , Marker3D (..)
  , Label3D (..)
  , StampedAsset2D (..)
  , OverlayNode (..)
  , Overlay2DLayer (..)
  , MeshNode (..)
  , CurveNode (..)
  , Scene3D (..)
  , hcat
  , vcat
  , strutX
  , strutY

    -- * Prepared frames
  , PreparedScene
  , MeshNodeId
  , NodeUpdate (..)
  , preparedMeshNodes
  , prepareScene
  , renderPreparedFrame
  , measurePreparedFrame

    -- * Rendering and shipout
  , TexLabel (..)
  , PdfTextMode (..)
  , PdfSpec (..)
  , SvgSpec (..)
  , defaultSvgSpec
  , PdfReport (..)
  , PdfFont (..)
  , PdfOccurrence (..)
  , CoordMode (..)
  , PlaybackMode (..)
  , ExportPolicy (..)
  , MdvaSpec (..)
  , AnimReport (..)
  , RdoProfile (..)
  , ScalarChannel (..)
  , IsoBandSpec (..)
  , ContourSpec (..)
  , BoxTransform
  , Selection
  , Edit (..)
  , SourceNode (..)
  , PaintRole (..)
  , PaintForm (..)
  , PenClass (..)
  , Endpoint (..)
  , PaintView
  , BandView
  , viewSource, viewRole, viewPen, viewForm
  , viewPanel, viewStack, viewChild, viewDerived
  , viewStart, viewEnd, viewArc, viewPhase, viewStrokeId
  , viewPath, viewBand
  , bandLevel, bandLevels, bandRange, bandColor, bandFillRule, bandRegions
  , allOf, anyOf, exceptFor
  , atPanel, atStack, fromNode, atChild, roles, formIs
  , visiblePen, hiddenPen, hiddenInScene, hiddenAboveFills
  , withTransformBudget, keepOnly, makeBands, makeContours, simplifyPaths, rewrite
  , renderScene
  , renderOverlay
  , transformBox
  , stackBoxes
  , shipoutPdf
  , shipoutSvg
  , shipoutGlb
  , beginAnim
  , pushAnimFrame
  , finishAnim
  , abortAnim
  , shipoutMdva
  ) where

import MathDraw.Core.Layout
import MathDraw.Core.Ops
import MathDraw.Core.Scene
import MathDraw.Core.Transform
import MathDraw.Core.Session
import MathDraw.Core.Text
import MathDraw.Core.Types
